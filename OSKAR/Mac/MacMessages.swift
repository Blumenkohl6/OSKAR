#if os(macOS)
import AppKit
import ApplicationServices
import Contacts

/// Nachrichten per WhatsApp oder iMessage – ohne sich durch die Oberfläche zu klicken.
/// WhatsApp: Nummer aus den Kontakten → `whatsapp://send?phone=…&text=…` öffnet genau diesen Chat mit dem Text im Feld
/// → Return → prüfen, dass das Feld leer ist. Ohne Nummer: im gerade offenen Chat (nach Prüfung des Chat-Namens) einfügen.
/// iMessage: AppleScript an „Nachrichten“.
/// Jeder Schritt wird nachgeprüft; das Ergebnis meldet nur, was wirklich passiert ist.
@MainActor
enum MacMessages {
    static let whatsAppIDs = ["net.whatsapp.WhatsApp", "desktop.WhatsApp"]

    struct Person { let name: String; let phones: [String]; let emails: [String] }

    /// Zuletzt gesendete Nachrichten (Empfänger + Text) – gegen doppeltes Senden.
    private static var sent: [(key: String, at: Date)] = []
    private static func key(_ input: JSON) -> String {
        let norm = { (s: String) in s.lowercased().filter { $0.isLetter || $0.isNumber } }
        return norm(input["to"]?.string ?? "") + "|" + norm(input["text"]?.string ?? "")
    }

    /// Uhrzeit, falls genau diese Nachricht in den letzten 10 Minuten schon rausging.
    static func alreadySent(_ input: JSON) -> String? {
        sent.removeAll { Date().timeIntervalSince($0.at) > 600 }
        guard let hit = sent.last(where: { $0.key == key(input) }) else { return nil }
        let f = DateFormatter(); f.dateFormat = "HH:mm"
        return f.string(from: hit.at)
    }

    struct Problem: Error { let message: String }

    /// Empfänger auflösen: erst Kontakte (Nummer), sonst bei WhatsApp den Chat bzw. die Gruppe per Name öffnen.
    /// `chat` = true heißt: der Chat ist jetzt offen, gesendet wird in den offenen Chat.
    static func resolveTarget(_ input: JSON) async -> Result<(name: String, chat: Bool), Problem> {
        switch await resolve(input) {
        case .success(let n): return .success((n, false))
        case .failure(let p):
            let imsg = (input["app"]?.string ?? "").lowercased().contains("imessage")
            guard !imsg, !p.message.hasPrefix("Mehrere"), !p.message.contains("vertauscht") else { return .failure(p) }
            switch await openChat(input["to"]?.string ?? "") {
            case .success(let title): return .success((title, true))
            case .failure: return .failure(Problem(message: "Weder ein Kontakt mit Nummer noch ein WhatsApp-Chat oder eine Gruppe heißt „\(input["to"]?.string ?? "")“ – nichts gesendet."))
            }
        }
    }

    // MARK: - Reaktionen

    /// Auf eine Nachricht im Chat `chat` reagieren. `match` = Text, Absender oder Uhrzeit der Nachricht.
    static func react(chat: String, match: String, emoji: String) async -> ToolOutput {
        guard AXIsProcessTrusted() else { return .error("OSKAR braucht die Bedienungshilfen-Erlaubnis.") }
        let title: String
        switch await openChat(chat) {
        case .success(let t): title = t
        case .failure(let p): return .error(p.message)
        }
        guard let wa = whatsAppApp(), let list = messageList(pid: wa.processIdentifier) else { return .error("Nachrichtenliste nicht gefunden.") }
        // Passende Nachrichten: jedes Wort von match muss in der Beschriftung vorkommen (Uhrzeit, Absender, Text)
        let words = match.lowercased().split(whereSeparator: { $0 == " " || $0 == "," }).map(String.init).filter { $0 != "uhr" && !$0.isEmpty }
        var hits: [(AXUIElement, String)] = []
        collect(list, depth: 0) { e in
            guard role(e) == "AXStaticText", let d: String = attr(e, kAXDescriptionAttribute) ?? attr(e, kAXTitleAttribute) else { return }
            let l = d.lowercased()
            guard l.contains("nachricht"), words.allSatisfy({ l.contains($0) }) else { return }
            hits.append((e, d))
        }
        guard let (msg, label) = hits.last else {
            return .error("Im Chat „\(title)“ ist keine sichtbare Nachricht mit „\(match)“ zu finden.")
        }
        if hits.count > 1, Set(hits.map(\.1)).count > 1 {
            return .error("Mehrere Nachrichten passen zu „\(match)“ – genauer angeben (Absender, Text oder Uhrzeit): " + hits.suffix(3).map { "„\($0.1.prefix(60))“" }.joined(separator: ", "))
        }
        guard await bringToFront(wa) else { return .error("WhatsApp ließ sich nicht nach vorne holen.") }
        let app = AXUIElementCreateApplication(wa.processIdentifier)
        func trayButtons() -> [AXUIElement] {
            var out: [AXUIElement] = []
            collect(app, depth: 0) { e in
                if ((attr(e, "AXIdentifier") as String?) ?? "").hasPrefix("ReactionsTray_ReactionButton") { out.append(e) }
            }
            return out
        }
        // Menü öffnen → „Reagieren“ → auf die Leiste warten; WhatsApp reagiert nicht jedes Mal sofort, daher bis zu 3 Versuche
        var tray: [AXUIElement] = []
        var sawItem = false
        for _ in 0..<3 where tray.isEmpty {
            guard AXUIElementPerformAction(msg, kAXShowMenuAction as CFString) == .success else { continue }
            var item: AXUIElement?
            for _ in 0..<8 where item == nil {
                try? await Task.sleep(for: .milliseconds(200))
                item = first(in: app, where: { role($0) == "AXMenuItem" && ((attr($0, kAXTitleAttribute) as String?) ?? "").contains("Reagieren") })
            }
            guard let item else { try? MacControl.key("escape"); continue }
            sawItem = true
            try? await Task.sleep(for: .milliseconds(250))
            AXUIElementPerformAction(item, kAXPressAction as CFString)
            for _ in 0..<8 where tray.isEmpty { try? await Task.sleep(for: .milliseconds(250)); tray = trayButtons() }
        }
        #if DEBUG
        if let dir = UserDefaults.standard.string(forKey: "oskarReactDebug") {
            let task = Process(); task.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture"); task.arguments = ["-x", dir + "/react.png"]
            try? task.run(); task.waitUntilExit()
            let wins = (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]]) ?? []
            for w in wins where (w[kCGWindowOwnerPID as String] as? pid_t) == wa.processIdentifier || (w[kCGWindowLayer as String] as? Int ?? 0) > 0 {
                print("WIN \(w[kCGWindowOwnerName as String] ?? "") layer=\(w[kCGWindowLayer as String] ?? "") \(((w[kCGWindowBounds as String] as? [String: Any]) ?? [:]).map { "\($0.key)=\($0.value)" }.sorted().joined(separator: ","))")
            }
            for w in (attr(app, kAXWindowsAttribute) as [AXUIElement]?) ?? [] { for l in dumpTree(w, maxLines: 500) where !l.contains("Nachricht von") && !l.contains("ChatListView") { print("AX \(l)") } }
            let sys = AXUIElementCreateSystemWide()
            if let f: AXUIElement = attr(sys, kAXFocusedUIElementAttribute) { print("FOCUS \(dumpTree(f, maxLines: 5).joined(separator: " / "))") }
        }
        #endif
        guard !tray.isEmpty else {
            try? MacControl.key("escape")
            return .error(sawItem ? "Die Reaktionsleiste von WhatsApp ist nicht erschienen – nicht reagiert." : "Im Menü der Nachricht gibt es kein „Reagieren“ – nicht reagiert.")
        }
        // Reaktionsleiste: Tasten „ReactionsTray_ReactionButton“ (Titel = Emoji) und „ReactionsTray_PlusSign“ für weitere
        func bare(_ x: String) -> String { x.unicodeScalars.filter { $0.value != 0xFE0F && $0.value != 0x200E }.map(String.init).joined().trimmingCharacters(in: .whitespaces) }
        let wanted = bare(emoji)
        func emojiLabel(_ e: AXUIElement) -> String {
            bare([kAXTitleAttribute, kAXDescriptionAttribute].compactMap { (k: String) -> String? in attr(e, k) }.first { !$0.isEmpty } ?? "")
        }
        let textWords = match.lowercased().split(separator: " ").map(String.init).filter { $0.count > 2 && $0.rangeOfCharacter(from: .decimalDigits) == nil }
        let before = chatPreview(pid: wa.processIdentifier, title: title)
        #if DEBUG
        print("REACTBEFORE \(before)")
        let force = UserDefaults.standard.bool(forKey: "oskarReactForce")
        #else
        let force = false
        #endif
        if !force, before.contains("reagiert"), before.contains(wanted), textWords.allSatisfy({ before.lowercased().contains($0) }) {
            try? MacControl.key("escape")
            return .text("Auf „\(label.prefix(80))“ war schon mit \(emoji) reagiert – nichts geändert (nochmal tippen würde die Reaktion entfernen).")
        }
        if let button = tray.first(where: { emojiLabel($0) == wanted }) {
            AXUIElementPerformAction(button, kAXPressAction as CFString)
        } else {
            // Anderes Emoji: „+“ öffnet die volle Auswahl mit Suche
            guard let plus = first(in: app, where: { ((attr($0, "AXIdentifier") as String?) ?? "") == "ReactionsTray_PlusSign" }) else {
                try? MacControl.key("escape")
                return .error("\(emoji) ist nicht in der Reaktionsleiste und „Weitere“ fehlt – nicht reagiert.")
            }
            AXUIElementPerformAction(plus, kAXPressAction as CFString)
            try? await Task.sleep(for: .milliseconds(900))
            // In der vollen Auswahl direkt nach der Taste mit dem Emoji suchen
            var pick = first(in: app) { e in role(e) == "AXButton" && emojiLabel(e) == wanted }
            if pick == nil {
                guard await bringToFront(wa) else { return .error("WhatsApp ließ sich nicht nach vorne holen – nicht reagiert.") }
                let term = emojiNames(emoji).first ?? emoji
                await paste(term)
                try? await Task.sleep(for: .milliseconds(800))
                // Sicherheitsnetz: Suchbegriff im Eingabefeld statt in der Emoji-Suche → löschen, nie Return (würde senden)
                if contains(composer(pid: wa.processIdentifier), term) {
                    try? MacControl.key("cmd+a"); try? MacControl.key("delete")
                    return .error("Die Emoji-Suche von WhatsApp war nicht bedienbar – nicht reagiert, nichts gesendet.")
                }
                pick = first(in: app) { e in role(e) == "AXButton" && emojiLabel(e) == wanted }
            }
            guard let pick else {
                try? MacControl.key("escape")
                return .error("\(emoji) ließ sich in der Emoji-Auswahl von WhatsApp nicht finden – nicht reagiert.")
            }
            AXUIElementPerformAction(pick, kAXPressAction as CFString)
        }
        // Prüfen: Beschriftung der Nachricht nennt jetzt die Reaktion
        try? await Task.sleep(for: .milliseconds(1000))
        var now = ""
        let list2 = messageList(pid: wa.processIdentifier) ?? list
        collect(list2, depth: 0) { e in
            if let d: String = attr(e, kAXDescriptionAttribute), d.hasPrefix(String(label.prefix(30))) { now = d }
        }
        #if DEBUG
        print("REACTLABEL vorher=\(label) nachher=\(now)")
        #endif
        var preview = chatPreview(pid: wa.processIdentifier, title: title)
        for _ in 0..<6 where !(preview.contains("reagiert") && preview.contains(wanted)) {
            try? await Task.sleep(for: .milliseconds(300)); preview = chatPreview(pid: wa.processIdentifier, title: title)
        }
        #if DEBUG
        print("REACTPREVIEW \(preview)")
        #endif
        if preview.contains("reagiert"), preview.contains(wanted) {
            return .text("Mit \(emoji) auf die Nachricht „\(label.replacingOccurrences(of: "\u{200E}", with: "").prefix(80))“ in „\(title)“ reagiert – in WhatsApp bestätigt.")
        }
        if now != label, now.contains(emoji) || now.contains(bare(emoji)) || now.lowercased().contains("reaktion") || now.lowercased().contains("reagiert") {
            return .text("Mit \(emoji) auf die Nachricht „\(label.prefix(80))“ in „\(title)“ reagiert.")
        }
        return .error("Reaktion angetippt, aber WhatsApp zeigt sie nicht an – bitte selbst kurz prüfen (falls vorher schon so reagiert war, wurde sie evtl. entfernt).")
    }

    /// Vorschautext des Chats in der Liste links („Meine Notizen (Du) | Du hast mit 👍 reagiert auf: …“).
    private static func chatPreview(pid: pid_t, title: String) -> String {
        guard let win = window(pid) else { return "" }
        let want = plain(title)
        var hit = ""
        collect(win, depth: 0) { e in
            guard hit.isEmpty, ["AXButton", "AXStaticText"].contains(role(e)) else { return }
            // Name und Vorschau stehen je nach Ansicht in Titel/Beschreibung/Wert – zusammensetzen
            let parts = [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute].compactMap { (k: String) -> String? in attr(e, k) }.filter { !$0.isEmpty }
            let l = parts.joined(separator: " | ")
            if let name = l.components(separatedBy: " | ").first, plain(name) == want, l.count > name.count + 3 { hit = l }
        }
        return hit.unicodeScalars.filter { $0.value != 0xFE0F && $0.value != 0x200E }.map(String.init).joined()
    }

    private static func emojiNames(_ e: String) -> [String] {
        let map: [String: [String]] = ["👎": ["daumen runter", "thumbs down"], "👍": ["daumen hoch", "thumbs up"], "❤️": ["herz", "heart"],
                                       "😂": ["tränen lachen", "lachen", "joy"], "😮": ["staunen", "open mouth"], "😢": ["weinen", "cry"],
                                       "🙏": ["gefaltete hände", "pray"], "🔥": ["feuer", "fire"], "🎉": ["party"], "😡": ["wütend", "angry"]]
        return map[e] ?? []
    }

    private static func first(in root: AXUIElement, where test: (AXUIElement) -> Bool) -> AXUIElement? {
        var hit: AXUIElement?
        func walk(_ e: AXUIElement, _ d: Int) {
            guard hit == nil, d < 30 else { return }
            if test(e) { hit = e; return }
            for k in (attr(e, kAXChildrenAttribute) as [AXUIElement]?) ?? [] { walk(k, d + 1) }
        }
        walk(root, 0)
        return hit
    }

    /// Empfänger eindeutig in den Kontakten finden. Liefert den vollen Kontaktnamen samt Nummer zur Anzeige in der Freigabe.
    static func resolve(_ input: JSON) async -> Result<String, Problem> {
        let to = (input["to"]?.string ?? "").trimmingCharacters(in: .whitespaces)
        let text = input["text"]?.string ?? ""
        guard !to.isEmpty else { return .failure(Problem(message: "Empfänger fehlt (to).")) }
        let imsg = (input["app"]?.string ?? "").lowercased().contains("imessage")
        let people: [Person]
        do { people = try await contacts(matching: to) } catch { return .failure(Problem(message: error.localizedDescription)) }
        let usable = people.filter { imsg ? (!$0.phones.isEmpty || !$0.emails.isEmpty) : !$0.phones.isEmpty }
        if usable.isEmpty {
            var swapped = false
            if !text.isEmpty, let other = try? await contacts(matching: text) { swapped = other.contains { !$0.phones.isEmpty } }
            return .failure(Problem(message: "Kein Kontakt „\(to)“ mit Nummer gefunden – nichts gesendet."
                + (swapped ? " Empfänger und Text sind offenbar vertauscht: „\(text)“ ist ein Kontakt. Rufe send_message mit to=\(text) und dem eigentlichen Nachrichtentext auf."
                           : " Prüfe, wer in der Anfrage der Empfänger ist (Name einer Person, „bei WA“ heißt per WhatsApp). Ist er unklar, frag den Nutzer.")))
        }
        let exact = usable.filter { $0.name.lowercased() == to.lowercased() }
        guard usable.count == 1 || exact.count == 1 else {
            return .failure(Problem(message: "Mehrere Kontakte passen zu „\(to)“: \(usable.prefix(6).map(\.name).joined(separator: ", ")). Frag den Nutzer, wen er meint."))
        }
        return .success((usable.count == 1 ? usable[0] : exact[0]).name)
    }

    /// Letzter Empfänger – für „schick hinterher …“ ohne Namen.
    static var lastRecipient: (name: String, app: String, at: Date)?

    static func run(_ input: JSON) async -> ToolOutput {
        let out = await perform(input)
        if !out.isError, input["send"]?.bool != false {
            sent.append((key(input), Date()))
            let app = (input["app"]?.string ?? "").lowercased().contains("imessage") ? "iMessage" : "WhatsApp"
            lastRecipient = (input["to"]?.string ?? "", app, Date())
        }
        return out
    }

    private static func perform(_ input: JSON) async -> ToolOutput {
        let app = (input["app"]?.string ?? "whatsapp").lowercased()
        let to = (input["to"]?.string ?? "").trimmingCharacters(in: .whitespaces)
        let text = (input["text"]?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let send = input["send"]?.bool ?? true
        let currentChat = input["current_chat"]?.bool ?? false
        guard !text.isEmpty else { return .error("Kein Nachrichtentext (text).") }
        guard !to.isEmpty || currentChat else { return .error("Empfänger fehlt (to).") }
        guard AXIsProcessTrusted() else { return .error("OSKAR braucht die Bedienungshilfen-Erlaubnis, um Nachrichten abzuschicken.") }
        if app.contains("imessage") || app.contains("nachricht") || app.contains("messages") || app == "sms" {
            return await iMessage(to: to, text: text, send: send)
        }
        return await whatsApp(to: to, text: text, send: send, currentChat: currentChat)
    }

    // MARK: - WhatsApp

    private static func whatsApp(to: String, text: String, send: Bool, currentChat: Bool) async -> ToolOutput {
        var shownName = to
        if !currentChat {
            let people: [Person]
            do { people = try await contacts(matching: to) } catch { return .error(error.localizedDescription) }
            let withPhone = people.filter { !$0.phones.isEmpty }
            if withPhone.count > 1 {
                let exact = withPhone.filter { $0.name.lowercased() == to.lowercased() }
                if exact.count != 1 {
                    return .error("Mehrere Kontakte passen zu „\(to)“: \(withPhone.prefix(6).map(\.name).joined(separator: ", ")). Frag den Nutzer, wen er meint, und rufe dann send_message mit dem vollen Namen auf.")
                }
                return await whatsAppURL(person: exact[0], text: text, send: send)
            }
            if let p = withPhone.first { return await whatsAppURL(person: p, text: text, send: send) }
            return .error("Für „\(to)“ gibt es keine Telefonnummer in den Kontakten. Öffne den Chat in WhatsApp selbst (cmd+f, Name tippen, Treffer anklicken, prüfen dass oben „\(to)“ steht) und rufe dann send_message mit current_chat=true und demselben to/text auf – nicht selbst tippen.")
        }
        // Gerade offener Chat: erst prüfen, dass es der richtige ist
        guard let wa = whatsAppApp() else { return .error("WhatsApp läuft nicht.") }
        guard await bringToFront(wa) else { return .error("WhatsApp ließ sich nicht nach vorne holen – nichts eingefügt.") }
        if !to.isEmpty, chatTitle(pid: wa.processIdentifier).map({ plain($0).contains(plain(to)) || plain(to).contains(plain($0)) }) != true,
           !windowShows(name: to, pid: wa.processIdentifier) {
            return .error("Der offene WhatsApp-Chat ist nicht als „\(to)“ zu erkennen – nichts eingefügt. Öffne zuerst den richtigen Chat.")
        }
        guard let field = composer(pid: wa.processIdentifier) else {
            return .error("Kein Eingabefeld im offenen WhatsApp-Chat gefunden – ist ein Chat geöffnet?")
        }
        AXUIElementSetAttributeValue(field, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        try? await Task.sleep(for: .milliseconds(150))
        await paste(text)
        try? await Task.sleep(for: .milliseconds(400))
        guard contains(composer(pid: wa.processIdentifier), text) else {
            return .error("Text ließ sich nicht ins Eingabefeld legen – nichts gesendet.")
        }
        shownName = to.isEmpty ? "den offenen Chat" : to
        return send ? await pressSend(pid: wa.processIdentifier, text: text, who: shownName) : .text("Steht im Eingabefeld des Chats mit \(shownName), nicht gesendet: „\(text)“")
    }

    private static func whatsAppURL(person: Person, text: String, send: Bool) async -> ToolOutput {
        let number = normalize(person.phones.first(where: isMobile) ?? person.phones[0])
        var c = URLComponents(); c.scheme = "whatsapp"; c.host = "send"
        c.queryItems = [URLQueryItem(name: "phone", value: number), URLQueryItem(name: "text", value: text)]
        guard let url = c.url else { return .error("Ungültige Nummer für \(person.name).") }
        guard NSWorkspace.shared.urlForApplication(toOpen: url) != nil else { return .error("WhatsApp ist auf diesem Mac nicht installiert.") }
        NSWorkspace.shared.open(url)
        // Warten, bis der Chat mit dem Text im Feld da ist
        var field: AXUIElement?
        for _ in 0..<30 {
            try? await Task.sleep(for: .milliseconds(250))
            if let wa = whatsAppApp(), let f = composer(pid: wa.processIdentifier), contains(f, text) { field = f; break }
        }
        guard let wa = whatsAppApp(), let field else {
            return .error("WhatsApp hat den Chat mit \(person.name) nicht mit dem Text geöffnet (Nummer \(number) evtl. nicht bei WhatsApp). Nichts gesendet.")
        }
        guard send else { return .text("Chat mit \(person.name) ist offen, der Text steht im Eingabefeld (nicht gesendet): „\(text)“") }
        AXUIElementSetAttributeValue(field, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        return await pressSend(pid: wa.processIdentifier, text: text, who: person.name)
    }

    /// Return drücken und prüfen, dass der Text das Eingabefeld verlassen hat.
    private static func pressSend(pid: pid_t, text: String, who: String) async -> ToolOutput {
        guard let app = NSRunningApplication(processIdentifier: pid), await bringToFront(app) else {
            return .error("WhatsApp kam nicht nach vorne – Text steht im Feld, aber nicht gesendet.")
        }
        try? MacControl.key("return")
        for _ in 0..<12 {
            try? await Task.sleep(for: .milliseconds(250))
            if !contains(composer(pid: pid), text) {
                return .text("Gesendet an \(who) per WhatsApp: „\(text)“")
            }
        }
        return .error("Return gedrückt, aber der Text steht noch im Feld – nicht gesendet. Nicht nochmal Return drücken; dem Nutzer sagen, dass die Nachricht bereitliegt.")
    }

    private static func whatsAppApp() -> NSRunningApplication? {
        NSWorkspace.shared.runningApplications.first { whatsAppIDs.contains($0.bundleIdentifier ?? "") }
    }

    // MARK: - iMessage

    private static func iMessage(to: String, text: String, send: Bool) async -> ToolOutput {
        let people: [Person]
        do { people = try await contacts(matching: to) } catch { return .error(error.localizedDescription) }
        let reachable = people.filter { !$0.phones.isEmpty || !$0.emails.isEmpty }
        guard !reachable.isEmpty else { return .error("„\(to)“ nicht in den Kontakten gefunden (keine Nummer oder E-Mail).") }
        let exact = reachable.filter { $0.name.lowercased() == to.lowercased() }
        guard reachable.count == 1 || exact.count == 1 else {
            return .error("Mehrere Kontakte passen zu „\(to)“: \(reachable.prefix(6).map(\.name).joined(separator: ", ")). Frag den Nutzer, wen er meint.")
        }
        let p = reachable.count == 1 ? reachable[0] : exact[0]
        let handle = p.phones.first.map { "+" + normalize($0) } ?? p.emails[0]
        guard send else {
            if let url = URL(string: "sms:\(handle)&body=\(text.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "")") {
                NSWorkspace.shared.open(url)
            }
            return .text("Nachrichten-Chat mit \(p.name) geöffnet, Text vorbereitet (nicht gesendet): „\(text)“")
        }
        let esc = { (s: String) in s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") }
        let script = """
        tell application "Messages"
            set s to 1st account whose service type = iMessage
            send "\(esc(text))" to participant "\(esc(handle))" of s
        end tell
        """
        do {
            _ = try await MacScript.appleScript(script, timeout: 20)
            return .text("Gesendet an \(p.name) per iMessage: „\(text)“")
        } catch {
            return .error("iMessage an \(p.name) ging nicht raus: \(error.localizedDescription)")
        }
    }

    // MARK: - Kontakte

    static func contacts(matching name: String) async throws -> [Person] {
        let store = CNContactStore()
        if CNContactStore.authorizationStatus(for: .contacts) != .authorized {
            let ok = (try? await store.requestAccess(for: .contacts)) ?? false
            guard ok else {
                throw NSError(domain: "OSKAR", code: 1, userInfo: [NSLocalizedDescriptionKey:
                    "Kein Zugriff auf die Kontakte – bitte in Systemeinstellungen → Datenschutz → Kontakte für OSKAR erlauben."])
            }
        }
        let keys: [CNKeyDescriptor] = [CNContactGivenNameKey, CNContactFamilyNameKey, CNContactNicknameKey, CNContactOrganizationNameKey,
                                       CNContactPhoneNumbersKey, CNContactEmailAddressesKey].map { $0 as CNKeyDescriptor }
        let found = (try? store.unifiedContacts(matching: CNContact.predicateForContacts(matchingName: name), keysToFetch: keys)) ?? []
        return found.map { c in
            let full = [c.givenName, c.familyName].filter { !$0.isEmpty }.joined(separator: " ")
            return Person(name: full.isEmpty ? (c.nickname.isEmpty ? c.organizationName : c.nickname) : full,
                          phones: c.phoneNumbers.map { $0.value.stringValue },
                          emails: c.emailAddresses.map { $0.value as String })
        }
    }

    /// Internationale Ziffern ohne „+“: „0171 …“ → „49171…“, „+49 …“/„0049 …“ → „49…“.
    static func normalize(_ phone: String) -> String {
        var d = phone.filter { $0.isNumber || $0 == "+" }
        if d.hasPrefix("+") { return String(d.dropFirst()) }
        if d.hasPrefix("00") { return String(d.dropFirst(2)) }
        if d.hasPrefix("0") {
            let cc = ["DE": "49", "AT": "43", "CH": "41", "NL": "31", "FR": "33", "IT": "39", "ES": "34", "GB": "44", "US": "1"]
            d = (cc[Locale.current.region?.identifier ?? "DE"] ?? "49") + d.dropFirst()
        }
        return d
    }

    private static func isMobile(_ phone: String) -> Bool {
        let n = normalize(phone)
        return n.hasPrefix("491") || n.hasPrefix("436") || n.hasPrefix("417")
    }

    // MARK: - Bedienungshilfen

    /// Das Nachrichten-Eingabefeld: fokussierter Textbereich, sonst der unterste Textbereich im vorderen Fenster.
    private static func composer(pid: pid_t) -> AXUIElement? {
        let app = AXUIElementCreateApplication(pid)
        if let f: AXUIElement = attr(app, kAXFocusedUIElementAttribute), role(f) == "AXTextArea" { return f }
        guard let win: AXUIElement = attr(app, kAXFocusedWindowAttribute) ?? attr(app, kAXMainWindowAttribute) else { return nil }
        var areas: [(AXUIElement, CGFloat)] = []
        collect(win, depth: 0) { e in
            if role(e) == "AXTextArea" { areas.append((e, position(e)?.y ?? 0)) }
        }
        return areas.max { $0.1 < $1.1 }?.0
    }

    private static func contains(_ field: AXUIElement?, _ text: String) -> Bool {
        guard let field, let v: String = attr(field, kAXValueAttribute) else { return false }
        let a = v.lowercased().filter { !$0.isWhitespace }, b = text.lowercased().filter { !$0.isWhitespace }
        return !b.isEmpty && a.contains(b.prefix(40))
    }

    // MARK: - Chat per Name öffnen (Personen ohne Nummer, Gruppen)

    /// Vergleichsform ohne Emoji, Satzzeichen und Groß/klein: „Bibrunde ☕️ und Frustsaufen“ → „bibrundeundfrustsaufen“
    static func plain(_ s: String) -> String {
        s.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(String.init).joined()
    }

    /// Öffnet in WhatsApp den Chat (Person oder Gruppe), dessen Name zu `name` passt – über die Suche.
    /// Liefert den echten Chat-Namen oder einen Fehlertext.
    static func openChat(_ name: String) async -> Result<String, Problem> {
        var running = whatsAppApp()
        if running == nil { running = await launchWhatsApp() }
        guard let wa = running else { return .failure(Problem(message: "WhatsApp läuft nicht und ließ sich nicht starten.")) }
        guard await bringToFront(wa) else { return .failure(Problem(message: "WhatsApp ließ sich nicht nach vorne holen – nichts eingegeben.")) }
        let pid = wa.processIdentifier
        let want = plain(name)
        guard !want.isEmpty else { return .failure(Problem(message: "Kein Chat-Name.")) }
        // Steht der Chat schon offen?
        if let title = chatTitle(pid: pid), plain(title).hasPrefix(want) || want.hasPrefix(plain(title)) && plain(title).count >= 4 {
            return .success(title)
        }
        // Suchfeld direkt fokussieren (cmd+f wirkt nicht immer), Namen eintragen und prüfen, dass er drinsteht
        func searchField() -> AXUIElement? {
            guard let win = window(pid) else { return nil }
            return first(in: win) { e in
                (attr(e, kAXSubroleAttribute) as String?) == "AXSearchField" || ((attr(e, "AXIdentifier") as String?) ?? "").contains("SearchBar_TextView")
            }
        }
        var typed = false
        for _ in 0..<3 where !typed {
            if let field = searchField() {
                AXUIElementSetAttributeValue(field, kAXFocusedAttribute as CFString, kCFBooleanTrue)
                if AXUIElementPerformAction(field, kAXPressAction as CFString) != .success { click(field) }
            } else {
                try? MacControl.key("cmd+f")
            }
            try? await Task.sleep(for: .milliseconds(500))
            // Erst ohne Tastatur: Wert direkt setzen
            if let field = searchField() { AXUIElementSetAttributeValue(field, kAXValueAttribute as CFString, name as CFString) }
            try? await Task.sleep(for: .milliseconds(400))
            if !plain((searchField().flatMap { attr($0, kAXValueAttribute) } as String?) ?? "").contains(want) {
                guard await bringToFront(wa) else { break }
                try? MacControl.key("cmd+a")
                try? await Task.sleep(for: .milliseconds(100))
                await paste(name)
                try? await Task.sleep(for: .milliseconds(500))
            }
            let value: String = searchField().flatMap { attr($0, kAXValueAttribute) } ?? ""
            typed = plain(value).contains(want)
        }
        guard typed else { return .failure(Problem(message: "Die WhatsApp-Suche nahm den Namen „\(name)“ nicht an.")) }
        let before = chatTitle(pid: pid)
        // Treffer in der Liste suchen und anklicken
        for _ in 0..<12 {
            try? await Task.sleep(for: .milliseconds(300))
            if let hit = listEntry(pid: pid, matching: want) {
                // Name des Treffers (vor „ | “), z. B. „Meine Notizen (Du)“
                let entryName = plain(([kAXTitleAttribute, kAXDescriptionAttribute].compactMap { (k: String) -> String? in attr(hit, k) }.first { !$0.isEmpty } ?? "")
                    .components(separatedBy: " | ").first ?? "")
                if AXUIElementPerformAction(hit, kAXPressAction as CFString) != .success { click(hit) }
                for _ in 0..<10 {
                    try? await Task.sleep(for: .milliseconds(250))
                    if let title = chatTitle(pid: pid), title != before || plain(title).contains(want) || (!entryName.isEmpty && plain(title) == entryName) {
                        // Suche leeren über die Schließen-Taste (kein Escape – das würde in WhatsApp den Chat schließen)
                        if let win = window(pid), let close = first(in: win, where: { ((attr($0, "AXIdentifier") as String?) ?? "").contains("SearchBar_DeleteButton") }) {
                            AXUIElementPerformAction(close, kAXPressAction as CFString)
                        }
                        return .success(title)
                    }
                }
            }
        }
        #if DEBUG
        if UserDefaults.standard.string(forKey: "oskarReactDebug") != nil, let win = window(pid) {
            for l in dumpTree(win, maxLines: 300) where !l.contains("Nachricht von") { print("SEARCH \(l)") }
        }
        #endif
        // Suche leeren über die Schließen-Taste (Escape würde einen offenen Chat schließen)
        if let win = window(pid), let close = first(in: win, where: { ((attr($0, "AXIdentifier") as String?) ?? "").contains("SearchBar_DeleteButton") }) {
            AXUIElementPerformAction(close, kAXPressAction as CFString)
        }
        return .failure(Problem(message: "In WhatsApp keinen Chat „\(name)“ gefunden."))
    }

    /// App wirklich nach vorne holen (seit macOS 14 klappt activate() aus dem Hintergrund nicht immer).
    /// Tastendrücke nur, wenn das true liefert – sonst landen sie in einer fremden App.
    static func bringToFront(_ app: NSRunningApplication) async -> Bool {
        let pid = app.processIdentifier
        func visible() -> Bool {
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return false }
            let wins = (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]) ?? []
            return wins.contains { ($0[kCGWindowOwnerPID as String] as? pid_t) == pid && ($0[kCGWindowLayer as String] as? Int) == 0 }
        }
        if visible() { return true }
        // 1. normal aktivieren, 2. Hauptfenster per Bedienungshilfen nach vorne, 3. über Launch Services öffnen (wechselt auch den Space)
        app.activate()
        for _ in 0..<4 { try? await Task.sleep(for: .milliseconds(200)); if visible() { return true } }
        let ax = AXUIElementCreateApplication(pid)
        AXUIElementSetAttributeValue(ax, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        if let win: AXUIElement = attr(ax, kAXMainWindowAttribute) ?? (attr(ax, kAXWindowsAttribute) as [AXUIElement]?)?.first {
            AXUIElementPerformAction(win, kAXRaiseAction as CFString)
        }
        for _ in 0..<4 { try? await Task.sleep(for: .milliseconds(200)); if visible() { return true } }
        if let url = app.bundleURL {
            let cfg = NSWorkspace.OpenConfiguration(); cfg.activates = true
            _ = try? await NSWorkspace.shared.openApplication(at: url, configuration: cfg)
        }
        for _ in 0..<10 { try? await Task.sleep(for: .milliseconds(250)); if visible() { return true } }
        return false
    }

    private static func launchWhatsApp() async -> NSRunningApplication? {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: whatsAppIDs[0])
                ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: whatsAppIDs[1]) else { return nil }
        _ = try? await NSWorkspace.shared.openApplication(at: url, configuration: .init())
        for _ in 0..<20 { try? await Task.sleep(for: .milliseconds(300)); if let a = whatsAppApp() { return a } }
        return nil
    }

    /// Titel des offenen Chats – WhatsApp beschriftet die Nachrichtenliste mit „Nachrichten im Chat mit <Name>“.
    static func chatTitle(pid: pid_t) -> String? {
        guard let list = messageList(pid: pid) else { return nil }
        // Bevorzugt die Kopfzeile („Meine Notizen (Du)“, „Bibrunde ☕️ … | Mitglieder: …“) – die Liste sagt beim eigenen Chat nur „Du“
        if let win = window(pid), let header = first(in: win, where: { ((attr($0, "AXIdentifier") as String?) ?? "") == "NavigationBar_HeaderViewButton" }) {
            let h = [kAXTitleAttribute, kAXDescriptionAttribute].compactMap { (k: String) -> String? in attr(header, k) }.first { !$0.isEmpty } ?? ""
            let name = (h.components(separatedBy: " | ").first ?? "").replacingOccurrences(of: "\u{200E}", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !name.isEmpty { return name }
        }
        let label = [kAXDescriptionAttribute, kAXTitleAttribute].compactMap { (k: String) -> String? in attr(list, k) }.first ?? ""
        for prefix in ["Nachrichten im Chat mit ", "Messages in chat with "] {
            if let r = label.range(of: prefix) { return String(label[r.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines) }
        }
        return nil
    }

    /// Die Nachrichtenliste des offenen Chats.
    static func messageList(pid: pid_t) -> AXUIElement? {
        guard let win = window(pid) else { return nil }
        var hit: AXUIElement?
        collect(win, depth: 0) { e in
            guard hit == nil, role(e) == "AXGroup" else { return }
            let d: String = attr(e, kAXDescriptionAttribute) ?? ""
            if d.contains("Nachrichten im Chat mit") || d.contains("Messages in chat with") { hit = e }
        }
        return hit
    }

    /// Treffer im Abschnitt „Chats“ der WhatsApp-Suche: passender Name, sonst der einzige Chat-Treffer
    /// (WhatsApp findet auch über Nummer/Kontaktnamen, z. B. „Philipp Weiß“ → „Meine Notizen (Du)“).
    private static func listEntry(pid: pid_t, matching want: String) -> AXUIElement? {
        guard let win = window(pid), let results = first(in: win, where: { e in
            role(e) == "AXGroup" && ["Suchergebnisse", "Search results"].contains(((attr(e, kAXDescriptionAttribute) as String?) ?? "").trimmingCharacters(in: .whitespaces))
        }) else { return nil }
        var section = ""
        var chats: [(AXUIElement, String)] = []
        for child in (attr(results, kAXChildrenAttribute) as [AXUIElement]?) ?? [] {
            if role(child) == "AXHeading" {
                var t = ""
                collect(child, depth: 0) { e in if let s: String = attr(e, kAXDescriptionAttribute) ?? attr(e, kAXTitleAttribute), !s.isEmpty { t = s } }
                if !t.isEmpty { section = plain(t) }
                continue
            }
            guard ["AXButton", "AXStaticText", "AXCell"].contains(role(child)), ["chats", "kontakte", "contacts", "gruppen", "groups"].contains(section) else { continue }
            let label = [kAXTitleAttribute, kAXDescriptionAttribute].compactMap { (k: String) -> String? in attr(child, k) }.first { !$0.isEmpty } ?? ""
            chats.append((child, label))
        }
        if let hit = chats.first(where: { plain($0.1).hasPrefix(want) || plain($0.1).contains(want) }) { return hit.0 }
        return chats.count == 1 ? chats[0].0 : nil
    }

    private static func window(_ pid: pid_t) -> AXUIElement? {
        let app = AXUIElementCreateApplication(pid)
        return attr(app, kAXFocusedWindowAttribute) ?? attr(app, kAXMainWindowAttribute)
    }

    private static func click(_ e: AXUIElement) {
        guard let p = position(e), let v: AXValue = attr(e, kAXSizeAttribute) else { return }
        var size = CGSize.zero; AXValueGetValue(v, .cgSize, &size)
        let pt = CGPoint(x: p.x + min(size.width / 2, 60), y: p.y + size.height / 2)
        for type in [CGEventType.leftMouseDown, .leftMouseUp] {
            CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: pt, mouseButton: .left)?.post(tap: .cghidEventTap)
        }
    }

    #if DEBUG
    /// Kontextmenü der ersten Nachricht öffnen, deren Beschriftung `match` enthält, Struktur der ganzen App ausgeben, wieder schließen.
    static func dumpMenu(pid: pid_t, match: String) async -> [String] {
        guard let list = messageList(pid: pid) else { return ["keine Nachrichtenliste"] }
        var target: AXUIElement?
        collect(list, depth: 0) { e in
            guard target == nil, let d: String = attr(e, kAXDescriptionAttribute) ?? attr(e, kAXTitleAttribute) else { return }
            if d.contains(match) { target = e }
        }
        guard let target else { return ["keine Nachricht mit „\(match)“"] }
        let r = AXUIElementPerformAction(target, "AXShowMenu" as CFString)
        try? await Task.sleep(for: .milliseconds(1200))
        var out = ["AXShowMenu → \(r.rawValue)"]
        let app = AXUIElementCreateApplication(pid)
        // „Reagieren“ wählen und ansehen, was dann erscheint
        var item: AXUIElement?
        collect(app, depth: 0) { e in
            guard item == nil, role(e) == "AXMenuItem", let t: String = attr(e, kAXTitleAttribute) else { return }
            if t.contains("Reagieren") { item = e }
        }
        if let item {
            out.append("Reagieren → \(AXUIElementPerformAction(item, kAXPressAction as CFString).rawValue)")
            try? await Task.sleep(for: .milliseconds(1500))
        }
        for w in (attr(app, kAXWindowsAttribute) as [AXUIElement]?) ?? [] {
            out.append("== Fenster")
            out += dumpTree(w, maxLines: 600)
        }
        for c in (attr(app, kAXChildrenAttribute) as [AXUIElement]?) ?? [] where role(c) != "AXWindow" && role(c) != "AXMenuBar" {
            out.append("== App-Kind \(role(c))")
            out += dumpTree(c, maxLines: 200)
        }
        try? MacControl.key("escape")
        try? await Task.sleep(for: .milliseconds(300))
        try? MacControl.key("escape")
        return out
    }

    static func dumpTree(_ root: AXUIElement, maxLines: Int) -> [String] {
        var out: [String] = []
        func walk(_ e: AXUIElement, _ d: Int) {
            guard d < 28, out.count < maxLines else { return }
            var names: CFArray?
            AXUIElementCopyActionNames(e, &names)
            let acts = ((names as? [String]) ?? []).filter { !$0.hasPrefix("AXScroll") && $0 != "AXCancel" }.joined(separator: ",")
            let label = [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute, "AXIdentifier"].compactMap { (k: String) -> String? in attr(e, k) }
                .filter { !$0.isEmpty }.joined(separator: " | ")
            let p = position(e).map { "@\(Int($0.x)),\(Int($0.y))" } ?? ""
            out.append(String(repeating: " ", count: d) + "\(role(e))/\((attr(e, kAXSubroleAttribute) as String?) ?? "") \(p) [\(acts)] \(label.prefix(70))")
            for k in (attr(e, kAXChildrenAttribute) as [AXUIElement]?) ?? [] { walk(k, d + 1) }
        }
        walk(root, 0)
        return out
    }

    /// Struktur des Fensters (Rollen, Aktionen, gekürzte Beschriftung) – nur zum Entwickeln.
    static func dump(pid: pid_t) -> [String] {
        guard let win = window(pid) else { return ["kein Fenster"] }
        var out: [String] = []
        func walk(_ e: AXUIElement, _ d: Int) {
            guard d < 28, out.count < 900 else { return }
            var names: CFArray?
            AXUIElementCopyActionNames(e, &names)
            let acts = ((names as? [String]) ?? []).filter { !["AXScrollToVisible"].contains($0) }.joined(separator: ",")
            let label = [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute, "AXIdentifier"].compactMap { (k: String) -> String? in attr(e, k) }
                .filter { !$0.isEmpty }.joined(separator: " | ")
            let p = position(e).map { "@\(Int($0.x)),\(Int($0.y))" } ?? ""
            out.append(String(repeating: " ", count: d) + "\(role(e))/\((attr(e, kAXSubroleAttribute) as String?) ?? "") \(p) [\(acts)] \(label.prefix(90))")
            for k in (attr(e, kAXChildrenAttribute) as [AXUIElement]?) ?? [] { walk(k, d + 1) }
        }
        walk(win, 0)
        return out
    }
    #endif

    /// Steht der Name sichtbar im Fenster (Chat-Kopf)?
    private static func windowShows(name: String, pid: pid_t) -> Bool {
        let app = AXUIElementCreateApplication(pid)
        guard let win: AXUIElement = attr(app, kAXFocusedWindowAttribute) ?? attr(app, kAXMainWindowAttribute) else { return false }
        let n = name.lowercased()
        var hit = false
        collect(win, depth: 0) { e in
            guard !hit, ["AXStaticText", "AXHeading", "AXButton"].contains(role(e)) else { return }
            for key in [kAXValueAttribute, kAXTitleAttribute, kAXDescriptionAttribute] {
                if let s: String = attr(e, key), s.lowercased().trimmingCharacters(in: .whitespaces).hasPrefix(n) { hit = true }
            }
        }
        return hit
    }

    private static func collect(_ e: AXUIElement, depth: Int, _ visit: (AXUIElement) -> Void) {
        guard depth < 30 else { return }
        visit(e)
        let kids: [AXUIElement] = attr(e, kAXChildrenAttribute) ?? []
        for k in kids { collect(k, depth: depth + 1, visit) }
    }

    private static func role(_ e: AXUIElement) -> String { attr(e, kAXRoleAttribute) ?? "" }

    private static func position(_ e: AXUIElement) -> CGPoint? {
        guard let v: AXValue = attr(e, kAXPositionAttribute) else { return nil }
        var p = CGPoint.zero
        return AXValueGetValue(v, .cgPoint, &p) ? p : nil
    }

    private static func attr<T>(_ e: AXUIElement, _ name: String) -> T? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(e, name as CFString, &v) == .success else { return nil }
        return v as? T
    }

    /// Über die Zwischenablage einfügen (zuverlässig auch bei Emoji/Umlauten), danach Zwischenablage wiederherstellen.
    private static func paste(_ text: String) async {
        let pb = NSPasteboard.general
        let saved = pb.string(forType: .string)
        pb.clearContents(); pb.setString(text, forType: .string)
        try? MacControl.key("cmd+v")
        try? await Task.sleep(for: .milliseconds(300))
        pb.clearContents()
        if let saved { pb.setString(saved, forType: .string) }
    }
}
#endif
