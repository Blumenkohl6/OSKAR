import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

// MARK: - Darstellung (Einstellungen → Darstellung)

/// Schriftgröße und -art des Chat-Verlaufs; alle Chat-Ansichten skalieren daran.
struct ChatStyle: Equatable {
    var size: CGFloat = 15
    var design: Font.Design = .default

    func font(_ scale: CGFloat = 1, weight: Font.Weight = .regular) -> Font {
        .system(size: (size * scale).rounded(), weight: weight, design: design)
    }
    func mono(_ scale: CGFloat = 1, weight: Font.Weight = .regular) -> Font {
        .system(size: (size * scale).rounded(), weight: weight, design: .monospaced)
    }

    static let designs: [(key: String, label: String, design: Font.Design)] = [
        ("default", "Standard", .default), ("rounded", "Abgerundet", .rounded),
        ("serif", "Serif", .serif), ("monospaced", "Monospace", .monospaced),
    ]
    static func design(_ key: String) -> Font.Design { designs.first { $0.key == key }?.design ?? .default }
}

private struct ChatStyleKey: EnvironmentKey { static let defaultValue = ChatStyle() }
extension EnvironmentValues {
    var chatStyle: ChatStyle {
        get { self[ChatStyleKey.self] }
        set { self[ChatStyleKey.self] = newValue }
    }
}

// MARK: - Arbeitsschritte (Werkzeugaufrufe)

/// Symbol, Name und Kurzbeschreibung eines Werkzeugaufrufs für den Verlauf.
struct ToolStepInfo {
    let icon: String
    let title: String
    let detail: String

    init(_ step: ToolStep) {
        let i = step.input
        func s(_ k: String) -> String { i[k]?.string ?? i[k]?.int.map(String.init) ?? "" }
        func q(_ v: String) -> String { v.isEmpty ? "" : "„\(Self.clip(v, 60))“" }
        func join(_ parts: String...) -> String { parts.filter { !$0.isEmpty }.joined(separator: " · ") }
        let action = s("action")

        switch step.name {
        case "get_calendar_events": (icon, title, detail) = ("calendar", "Kalender", join("lesen", Self.range(s("from"), s("to"))))
        case "create_calendar_event": (icon, title, detail) = ("calendar.badge.plus", "Kalender", join("Termin anlegen", q(s("title"))))
        case "get_reminders": (icon, title, detail) = ("checklist", "Erinnerungen", "lesen")
        case "create_reminder": (icon, title, detail) = ("checklist", "Erinnerungen", join("anlegen", q(s("title"))))
        case "edit_reminder":
            let verb = ["rename": "umbenennen", "reschedule": "verschieben", "complete": "abhaken", "delete": "löschen"][s("action")] ?? "ändern"
            (icon, title, detail) = ("checklist", "Erinnerungen", join(verb, q(s("match"))))
        case "whatsapp_react":
            (icon, title, detail) = ("face.smiling", "WhatsApp", join("reagieren " + s("emoji"), q(s("chat"))))
        case "send_message":
            (icon, title, detail) = ("paperplane", s("app").lowercased().contains("imessage") ? "iMessage" : "WhatsApp",
                                     join(s("to"), q(s("text"))))
        case "rewind":
            let verb = ["at": "zu einer Zeit", "summary": "Überblick", "audio": "letzte Sekunden"][s("action")] ?? q(s("query"))
            (icon, title, detail) = ("clock.arrow.circlepath", "Rewind", verb)
        case "situation_reminder":
            let verb = ["list": "anzeigen", "delete": "löschen"][s("action")] ?? "merken"
            (icon, title, detail) = ("location.viewfinder", "Erinnerung an Situation", join(verb, q(s("text"))))
        case "get_weather": (icon, title, detail) = ("cloud.sun", "Wetter", "abfragen")
        case "get_travel_time": (icon, title, detail) = ("car", "Fahrzeit", q(s("destination")))
        case "play_music": (icon, title, detail) = ("music.note", "Spotify", join("abspielen", q(s("query"))))
        case "music_control":
            let names = ["pause": "Pause", "resume": "weiter", "next": "nächster Song", "previous": "vorheriger Song", "volume": "Lautstärke"]
            (icon, title, detail) = ("playpause", "Spotify", join(names[action] ?? action, s("volume").isEmpty ? "" : "\(s("volume")) %"))
        case "remember_fact": (icon, title, detail) = ("brain", "Gedächtnis", join("merken", q(s("text"))))
        case "forget_fact": (icon, title, detail) = ("brain", "Gedächtnis", join("vergessen", q(s("text"))))
        case "manage_alarms":
            let names = ["list": "auflisten", "set": "stellen", "change": "ändern", "enable": "einschalten", "disable": "ausschalten",
                         "delete": "löschen", "safewake_on": "SafeWake an", "safewake_off": "SafeWake aus",
                         "briefing_on": "Briefing an", "briefing_off": "Briefing aus", "stop_followups": "Nachwecker stoppen"]
            (icon, title, detail) = ("alarm", "Wecker", join(names[action] ?? action, s("time")))
        case "browser":
            (icon, title, detail) = ("globe", "Browser", join(action, q(s("query")), Self.host(s("url")),
                                                              s("target").isEmpty ? "" : "[\(s("target"))]", q(s("text"))))
        case "find_places": (icon, title, detail) = ("mappin.and.ellipse", "Orte", join("suchen", q(s("query"))))
        case "show_places": (icon, title, detail) = ("map", "Karte", join("zeigen", s("numbers")))
        case "navigate": (icon, title, detail) = ("arrow.triangle.turn.up.right.diamond", "Navigation", q(s("destination")))
        case "open_app": (icon, title, detail) = ("app.badge", "App öffnen", join(s("app"), q(s("text"))))
        case "open_url": (icon, title, detail) = ("link", "Link öffnen", Self.clip(s("url"), 60))
        case "run_shortcut": (icon, title, detail) = ("square.stack.3d.up", "Kurzbefehl", action == "list" ? "auflisten" : join(q(s("name")), q(s("input"))))
        case "mac_apps": (icon, title, detail) = ("macwindow", "Apps", join(action, s("name")))
        case "task_result":
            let ok = i["success"]?.bool == true
            (icon, title, detail) = (ok ? "checkmark.seal" : "exclamationmark.triangle", "Erfolgskontrolle",
                                     join(ok ? "erreicht" : "nicht erreicht", q(s("evidence"))))
        case "mac_ui":
            let target = action == "menu" ? q(s("path")) : s("ref").isEmpty ? "" : "[\(s("ref"))]"
            let verb = action == "press" && i["double"]?.bool == true ? "doppelklicken" : Self.uiAction(action)
            (icon, title, detail) = ("cursorarrow.click.2", s("app").isEmpty ? "App bedienen" : s("app"),
                                     join(verb, target, q(s("text"))))
        case "mac_files":
            let verb = ["find": "suchen", "list": "auflisten", "reveal": "zeigen", "open": "öffnen"][action] ?? action
            let path = s("path").split(separator: "/").last.map(String.init) ?? ""
            (icon, title, detail) = ("folder", "Dateien", join(verb, q(s("query")), s("folder"), q(path)))
        case "mac_notes": (icon, title, detail) = ("note.text", "Notizen", join(Self.notesAction(action), q(s("query")), q(s("title")), q(s("folder"))))
        case "mac_screenshot": (icon, title, detail) = ("camera.viewfinder", "Bildschirm", "Screenshot")
        case "mac_click": (icon, title, detail) = ("cursorarrow.click", "Klick", "\(s("x")), \(s("y"))")
        case "mac_type": (icon, title, detail) = ("keyboard", "Tippen", q(s("text")))
        case "mac_key": (icon, title, detail) = ("command", "Taste", s("combo"))
        case "mac_scroll": (icon, title, detail) = ("arrow.up.and.down", "Scrollen", s("lines"))
        case "mac_applescript":
            let first = s("script").split(separator: "\n").first.map { String($0).trimmingCharacters(in: .whitespaces) } ?? ""
            (icon, title, detail) = ("applescript", "AppleScript", Self.clip(first, 70))
        default: (icon, title, detail) = ("wrench.and.screwdriver", step.name, "")
        }
    }

    private static func uiAction(_ a: String) -> String {
        ["inspect": "Fenster lesen", "press": "drücken", "set_text": "Text eintragen", "read": "lesen", "menu": "Menü"][a] ?? a
    }
    private static func notesAction(_ a: String) -> String {
        ["search": "suchen", "list": "auflisten", "folders": "Ordner", "read": "lesen", "create": "anlegen",
         "append": "ergänzen", "show": "öffnen"][a] ?? a
    }
    private static func host(_ url: String) -> String { URL(string: url)?.host() ?? clip(url, 40) }
    private static func range(_ from: String, _ to: String) -> String {
        guard !from.isEmpty else { return "" }
        return to.isEmpty ? from.replacingOccurrences(of: "T", with: " ") : "\(from.prefix(10)) – \(to.prefix(10))"
    }
    static func clip(_ s: String, _ n: Int) -> String {
        let flat = s.replacingOccurrences(of: "\n", with: " ")
        return flat.count > n ? String(flat.prefix(n)) + "…" : flat
    }
}

/// Aufeinanderfolgende Werkzeugaufrufe als ein Block: Kopfzeile mit Zusammenfassung, aufklappbar.
/// Solange gearbeitet wird, ist der Block offen; danach klappt er zu.
struct ToolStepsView: View {
    @Environment(\.chatStyle) private var style
    let steps: [ChatLine]
    let accent: Color
    /// OSKAR arbeitet noch an dieser Aufgabe (auch zwischen zwei Werkzeugen) → Block bleibt offen.
    var active = false
    @State private var expanded: Bool?
    @State private var openStep: UUID?

    private var running: Bool { active || steps.contains { $0.step?.state == .running } }
    /// Während der Arbeit offen, danach automatisch zu – außer der Nutzer hat selbst auf- oder zugeklappt.
    private var isOpen: Bool { expanded ?? running }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { withAnimation(.snappy) { expanded = !isOpen } } label: { header }
                .buttonStyle(.plain)
            if isOpen {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(steps) { line in
                        if let step = line.step { row(line.id, step) }
                    }
                }
                .padding(.top, 6)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.white.opacity(0.08)))
    }

    private var header: some View {
        let infos = steps.compactMap { $0.step.map(ToolStepInfo.init) }
        var titles: [String] = []
        for t in infos.map(\.title) where !titles.contains(t) { titles.append(t) }
        let failed = steps.filter { $0.step?.state == .failed }.count
        let denied = steps.filter { $0.step?.state == .denied }.count
        return HStack(spacing: 8) {
            if running {
                ProgressView().controlSize(.small).tint(accent)
            } else {
                Image(systemName: "gearshape.2").foregroundStyle(accent.opacity(0.9))
            }
            Text(running ? "Arbeitet" : steps.count == 1 ? "1 Schritt" : "\(steps.count) Schritte")
                .fontWeight(.semibold)
            Text(titles.prefix(4).joined(separator: ", ") + (titles.count > 4 ? " …" : ""))
                .foregroundStyle(.white.opacity(0.5))
                .lineLimit(1)
            if denied > 0 { badge("\(denied) abgelehnt", .orange) }
            if failed > 0 { badge("\(failed) Fehler", .red) }
            Spacer(minLength: 4)
            Image(systemName: "chevron.right")
                .font(style.font(0.7, weight: .bold))
                .rotationEffect(.degrees(isOpen ? 90 : 0))
                .foregroundStyle(.white.opacity(0.4))
        }
        .font(style.font(0.82))
        .foregroundStyle(.white.opacity(0.85))
        .contentShape(Rectangle())
    }

    private func badge(_ text: String, _ color: Color) -> some View {
        Text(text).font(style.font(0.72, weight: .semibold))
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(color.opacity(0.18), in: Capsule())
            .foregroundStyle(color)
    }

    @ViewBuilder
    private func row(_ id: UUID, _ step: ToolStep) -> some View {
        let info = ToolStepInfo(step)
        let showResult = openStep == id && !step.result.isEmpty
        VStack(alignment: .leading, spacing: 4) {
            Button {
                withAnimation(.snappy) { openStep = openStep == id ? nil : id }
            } label: {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: info.icon)
                        .frame(width: 16)
                        .foregroundStyle(accent.opacity(0.85))
                    Text(info.title).fontWeight(.medium)
                    if !info.detail.isEmpty {
                        Text(info.detail).foregroundStyle(.white.opacity(0.5)).lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    stateIcon(step)
                }
                .font(style.font(0.82))
                .foregroundStyle(.white.opacity(0.85))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(step.result.isEmpty)

            if showResult {
                ScrollView {
                    Text(step.result)
                        .font(style.mono(0.74))
                        .foregroundStyle(step.state == .done ? .white.opacity(0.6) : stateColor(step).opacity(0.9))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                }
                .frame(maxHeight: 160)
                .padding(8)
                .background(.black.opacity(0.25), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .padding(.leading, 24)
            }
        }
        .padding(.vertical, 3)
    }

    @ViewBuilder
    private func stateIcon(_ step: ToolStep) -> some View {
        switch step.state {
        case .running: ProgressView().controlSize(.mini).tint(accent)
        case .done:
            HStack(spacing: 4) {
                if step.duration >= 1 {
                    Text(String(format: "%.0f s", step.duration)).font(style.font(0.72).monospacedDigit()).foregroundStyle(.white.opacity(0.35))
                }
                Image(systemName: "checkmark").font(.caption2.weight(.bold)).foregroundStyle(.green.opacity(0.8))
            }
        case .failed: Image(systemName: "xmark").font(.caption2.weight(.bold)).foregroundStyle(.red)
        case .denied: Image(systemName: "hand.raised.fill").font(.caption2).foregroundStyle(.orange)
        case .needsInfo: Image(systemName: "questionmark.circle.fill").font(.caption2).foregroundStyle(.yellow)
        }
    }

    private func stateColor(_ step: ToolStep) -> Color {
        switch step.state { case .failed: .red; case .denied: .orange; default: .white }
    }
}

// MARK: - Markdown

/// Stellt Markdown-Blöcke dar: Überschriften, Trennlinien, Listen, Zitate, Code und Tabellen;
/// innerhalb der Zeilen fett, kursiv, Code und Links.
struct MarkdownText: View {
    @Environment(\.chatStyle) private var style
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(Self.blocks(text).enumerated()), id: \.offset) { _, block in
                view(for: block)
            }
        }
    }

    enum Block {
        case heading(Int, String), paragraph(String), bullet(Int, String), numbered(Int, String, String)
        case quote(String), code(String), rule, table([[String]])
    }

    @ViewBuilder
    private func view(for block: Block) -> some View {
        switch block {
        case .heading(let level, let s):
            Self.inline(s)
                .font(level == 1 ? style.font(1.35, weight: .bold) : level == 2 ? style.font(1.18, weight: .semibold) : style.font(1.05, weight: .semibold))
                .padding(.top, level <= 2 ? 4 : 2)
        case .paragraph(let s):
            Self.inline(s).fixedSize(horizontal: false, vertical: true)
        case .bullet(let indent, let s):
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(indent > 0 ? "◦" : "•").foregroundStyle(.white.opacity(0.5))
                Self.inline(s).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.leading, CGFloat(indent) * 14)
        case .numbered(let indent, let n, let s):
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(n).monospacedDigit().foregroundStyle(.white.opacity(0.5))
                Self.inline(s).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.leading, CGFloat(indent) * 14)
        case .quote(let s):
            HStack(spacing: 8) {
                RoundedRectangle(cornerRadius: 1).fill(.white.opacity(0.3)).frame(width: 3)
                Self.inline(s).italic().foregroundStyle(.white.opacity(0.7)).fixedSize(horizontal: false, vertical: true)
            }
        case .code(let s):
            ScrollView(.horizontal, showsIndicators: false) {
                Text(s).font(style.mono(0.88)).textSelection(.enabled)
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.black.opacity(0.3), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        case .rule:
            Rectangle().fill(.white.opacity(0.15)).frame(height: 1).padding(.vertical, 4)
        case .table(let rows):
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 4) {
                ForEach(Array(rows.enumerated()), id: \.offset) { i, row in
                    GridRow {
                        ForEach(Array(row.enumerated()), id: \.offset) { _, cell in
                            Self.inline(cell).fontWeight(i == 0 ? .semibold : .regular)
                        }
                    }
                    if i == 0 { Divider().gridCellUnsizedAxes(.horizontal) }
                }
            }
            .font(style.font(0.88))
            .padding(8)
            .background(.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
    }

    /// Zeile mit Inline-Markdown (fett, kursiv, Code, Links).
    static func inline(_ s: String) -> Text {
        let opts = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        if let a = try? AttributedString(markdown: s, options: opts) { return Text(a) }
        return Text(s)
    }

    // MARK: Zerlegen

    private static let headingRx = try! NSRegularExpression(pattern: #"^(#{1,6})\s+(.*?)\s*#*\s*$"#)
    private static let bulletRx = try! NSRegularExpression(pattern: #"^(\s*)[-*+•]\s+(.*)$"#)
    private static let numberRx = try! NSRegularExpression(pattern: #"^(\s*)(\d+[.)])\s+(.*)$"#)
    private static let ruleRx = try! NSRegularExpression(pattern: #"^\s*([-*_])(\s*\1){2,}\s*$"#)

    static func blocks(_ text: String) -> [Block] {
        var out: [Block] = []
        var para: [String] = []
        var code: [String]? = nil
        var table: [[String]] = []

        func flushPara() { if !para.isEmpty { out.append(.paragraph(para.joined(separator: "\n"))); para = [] } }
        func flushTable() { if !table.isEmpty { out.append(.table(table)); table = [] } }

        for raw in text.components(separatedBy: "\n") {
            let line = raw.replacingOccurrences(of: "\r", with: "")
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                if let c = code { out.append(.code(c.joined(separator: "\n"))); code = nil }
                else { flushPara(); flushTable(); code = [] }
                continue
            }
            if code != nil { code!.append(line); continue }

            // Tabellen: | a | b |
            if trimmed.hasPrefix("|") && trimmed.hasSuffix("|") && trimmed.count > 1 {
                flushPara()
                let cells = trimmed.dropFirst().dropLast().split(separator: "|", omittingEmptySubsequences: false)
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                if !cells.allSatisfy({ $0.allSatisfy { "-: ".contains($0) } }) { table.append(cells) }
                continue
            }
            flushTable()

            let ns = line as NSString
            let r = NSRange(location: 0, length: ns.length)
            if trimmed.isEmpty { flushPara(); continue }
            if ruleRx.firstMatch(in: line, range: r) != nil { flushPara(); out.append(.rule); continue }
            if let m = headingRx.firstMatch(in: line, range: r) {
                flushPara(); out.append(.heading(m.range(at: 1).length, ns.substring(with: m.range(at: 2)))); continue
            }
            if let m = bulletRx.firstMatch(in: line, range: r) {
                flushPara(); out.append(.bullet(m.range(at: 1).length / 2, ns.substring(with: m.range(at: 2)))); continue
            }
            if let m = numberRx.firstMatch(in: line, range: r) {
                flushPara(); out.append(.numbered(m.range(at: 1).length / 2, ns.substring(with: m.range(at: 2)), ns.substring(with: m.range(at: 3)))); continue
            }
            if trimmed.hasPrefix(">") {
                flushPara(); out.append(.quote(String(trimmed.dropFirst()).trimmingCharacters(in: .whitespaces))); continue
            }
            para.append(line)
        }
        if let c = code { out.append(.code(c.joined(separator: "\n"))) }
        flushPara(); flushTable()
        return out
    }

    /// Markdown-Zeichen entfernen, damit die Stimme keine Rauten, Sternchen oder Trennlinien vorliest.
    /// Emotions-Tags wie „[freude]“ bleiben erhalten.
    static func speakable(_ text: String) -> String {
        var lines: [String] = []
        var inCode = false
        for raw in text.components(separatedBy: "\n") {
            let t = raw.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("```") { inCode.toggle(); continue }
            if inCode { continue } // Code wird nicht vorgelesen
            let r = NSRange(location: 0, length: (raw as NSString).length)
            if ruleRx.firstMatch(in: raw, range: r) != nil { continue }
            if t.hasPrefix("|") {
                let cells = t.split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                if cells.allSatisfy({ $0.allSatisfy { "-: ".contains($0) } }) { continue }
                lines.append(cells.joined(separator: ", ")); continue
            }
            var l = raw
            for (pattern, template) in [
                (#"^\s*#{1,6}\s+"#, ""), (#"^\s*[-*+•]\s+"#, ""), (#"^\s*>\s?"#, ""),
                (#"\*\*(.+?)\*\*"#, "$1"), (#"__(.+?)__"#, "$1"), (#"(?<![\w*])\*(?!\s)(.+?)(?<!\s)\*(?![\w*])"#, "$1"),
                (#"`([^`]+)`"#, "$1"), (#"\[([^\]]+)\]\((?:[^)]+)\)"#, "$1"),
            ] {
                l = l.replacingOccurrences(of: pattern, with: template, options: .regularExpression)
            }
            lines.append(l.trimmingCharacters(in: CharacterSet(charactersIn: ", ")))
        }
        return lines.joined(separator: "\n")
    }
}

// MARK: - Kopieren

/// Kleines Kopier-Symbol unter einer Nachricht; zeigt kurz ein Häkchen als Bestätigung.
struct CopyButton: View {
    @Environment(\.chatStyle) private var style
    let text: String
    @State private var copied = false

    var body: some View {
        Button {
            #if os(macOS)
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            #else
            UIPasteboard.general.string = text
            #endif
            withAnimation(.snappy) { copied = true }
            Task { try? await Task.sleep(for: .seconds(1.5)); withAnimation(.snappy) { copied = false } }
        } label: {
            Label(copied ? "Kopiert" : "Kopieren", systemImage: copied ? "checkmark" : "doc.on.doc")
                .labelStyle(.iconOnly)
                .font(style.font(0.75, weight: .medium))
                .foregroundStyle(copied ? .green.opacity(0.9) : .white.opacity(0.4))
                .frame(width: 24, height: 20)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Nachricht kopieren")
        .accessibilityLabel("Nachricht kopieren")
    }
}
