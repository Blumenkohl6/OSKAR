import Foundation
import Observation
import WebKit
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// OSKARs eigener Browser. Läuft unsichtbar im Hintergrund; über den Globus oben kann man zusehen,
/// sich anmelden oder selbst eingreifen. Anmeldungen bleiben gespeichert (eigener Website-Speicher).
/// Kritische Klicks (Kaufen, Bezahlen, Absenden …) fragt die App immer erst beim Nutzer nach.
@Observable
@MainActor
final class OskarBrowser: NSObject, WKNavigationDelegate, WKUIDelegate {
    static let shared = OskarBrowser()

    let webView: WKWebView
    private(set) var title = ""
    private(set) var url: URL?
    private(set) var isLoading = false
    /// Wurde in dieser Sitzung schon etwas geladen? (Dann zeigt die Oberfläche den Globus.)
    private(set) var used = false
    /// Möchte der Nutzer zusehen? (Browser-Ansicht geöffnet)
    var showSheet = false

    /// Offene Rückfrage für einen kritischen Klick.
    private(set) var pendingConfirmation: String?
    private var confirmContinuation: CheckedContinuation<Bool, Never>?
    private var loadContinuations: [CheckedContinuation<Void, Never>] = []

    override init() {
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = .default()
        #if os(iOS)
        cfg.allowsInlineMediaPlayback = true
        #endif
        webView = WKWebView(frame: CGRect(origin: .zero, size: Self.screenSize), configuration: cfg)
        super.init()
        webView.navigationDelegate = self
        webView.uiDelegate = self
        #if os(iOS)
        // iPhone: mobile Seiten; iPad: wie Safari auf dem iPad die Desktop-Ansicht (passt zum breiten Bildschirm)
        webView.customUserAgent = UIDevice.current.userInterfaceIdiom == .pad
            ? "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"
            : "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"
        #else
        webView.customUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"
        #endif
    }

    /// Größe des Bildschirms in Punkten – der Browser rendert Seiten im selben Seitenverhältnis.
    static var screenSize: CGSize {
        #if os(iOS)
        let windowScene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        return windowScene?.screen.bounds.size ?? CGSize(width: 390, height: 844)
        #else
        return NSScreen.main?.visibleFrame.size ?? CGSize(width: 1280, height: 800)
        #endif
    }

    // MARK: Werkzeug-Einstieg

    /// Führt eine Browser-Aktion aus und liefert eine kurze Beschreibung des Ergebnisses (für das Modell).
    func run(action: String, url: String?, query: String?, target: String?, text: String?, submit: Bool) async -> String {
        switch action.lowercased() {
        case "search":
            guard let q = query ?? text, !q.isEmpty else { return "Fehler: Suchbegriff fehlt." }
            var c = URLComponents(string: "https://html.duckduckgo.com/html/")!
            c.queryItems = [.init(name: "q", value: q)]
            await load(c.url!)
            return await describe(maxText: 2500, maxElements: 25)
        case "open":
            guard var s = url ?? query, !s.isEmpty else { return "Fehler: URL fehlt." }
            s = s.trimmingCharacters(in: .whitespacesAndNewlines)
            if !s.contains("://") { s = "https://" + s }
            guard let u = URL(string: s) else { return "Fehler: Ungültige URL." }
            await load(u)
            return await describe(maxText: 3000, maxElements: 40)
        case "read":
            guard used else { return "Fehler: Es ist noch keine Seite offen. Erst 'open' oder 'search'." }
            return await describe(maxText: 6000, maxElements: 60)
        case "click":
            return await click(target ?? text ?? "")
        case "type":
            return await type(target ?? "", text: text ?? "", submit: submit)
        case "back":
            guard webView.canGoBack else { return "Fehler: Keine vorherige Seite." }
            webView.goBack()
            await waitForLoad()
            return await describe(maxText: 2000, maxElements: 30)
        case "show":
            showSheet = true
            return "Browser für den Nutzer geöffnet."
        default:
            return "Fehler: Unbekannte Aktion „\(action)“."
        }
    }

    // MARK: Laden

    func load(_ u: URL) async {
        used = true
        webView.load(URLRequest(url: u, timeoutInterval: 20))
        await waitForLoad()
    }

    private func waitForLoad(timeout: Double = 15) async {
        // Bis zu 2 s warten, ob überhaupt eine Navigation beginnt (Klicks und Weiterleitungen starten verzögert)
        let before = webView.url
        for _ in 0..<13 {
            if webView.isLoading || webView.url != before { break }
            try? await Task.sleep(for: .milliseconds(150))
        }
        guard webView.isLoading else { try? await Task.sleep(for: .milliseconds(300)); return }
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            loadContinuations.append(c)
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(timeout))
                self.finishLoads()
            }
        }
        // Seiten mit Nachladen etwas Zeit geben
        try? await Task.sleep(for: .milliseconds(600))
    }

    private func finishLoads() {
        let cs = loadContinuations
        loadContinuations = []
        cs.forEach { $0.resume() }
        isLoading = webView.isLoading
        title = webView.title ?? ""
        url = webView.url
    }

    nonisolated func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        Task { @MainActor in self.isLoading = true; self.used = true }
    }
    nonisolated func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        Task { @MainActor in self.finishLoads() }
    }
    nonisolated func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        Task { @MainActor in self.finishLoads() }
    }
    nonisolated func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        Task { @MainActor in
            self.lastLoadError = error.localizedDescription
            self.finishLoads()
        }
    }
    private var lastLoadError: String?

    /// Links mit target=_blank (neues Fenster) im selben Browser öffnen.
    nonisolated func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                             for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if navigationAction.targetFrame == nil { webView.load(navigationAction.request) }
        return nil
    }

    // MARK: Lesen

    /// Seitentext plus nummerierte, anklickbare Elemente.
    private func describe(maxText: Int, maxElements: Int) async -> String {
        if let e = lastLoadError { lastLoadError = nil; return "Fehler: Seite konnte nicht geladen werden (\(e))." }
        let js = """
        (() => {
          const vis = el => { const r = el.getBoundingClientRect(); const s = getComputedStyle(el);
            return r.width > 0 && r.height > 0 && s.visibility !== 'hidden' && s.display !== 'none'; };
          const label = el => (el.innerText || el.value || el.getAttribute('aria-label') || el.getAttribute('placeholder')
            || el.getAttribute('title') || el.getAttribute('name') || el.getAttribute('alt') || '').replace(/\\s+/g, ' ').trim().slice(0, 80);
          const els = [...document.querySelectorAll('a[href], button, input:not([type=hidden]), select, textarea, [role=button], [role=link], [onclick]')]
            .filter(vis).filter(el => label(el) || ['input','select','textarea'].includes(el.tagName.toLowerCase())).slice(0, \(maxElements));
          let n = 0;
          document.querySelectorAll('[data-oskar]').forEach(e => e.removeAttribute('data-oskar'));
          const list = els.map(el => { n++; el.setAttribute('data-oskar', n);
            const tag = el.tagName.toLowerCase(); const type = (el.getAttribute('type') || '').toLowerCase();
            const kind = tag === 'a' ? 'Link' : tag === 'button' || el.getAttribute('role') === 'button' || type === 'submit' ? 'Knopf'
              : tag === 'select' ? 'Auswahl' : type === 'password' ? 'Passwortfeld' : type === 'checkbox' ? 'Häkchen' : (tag === 'input' || tag === 'textarea') ? 'Feld' : tag;
            return '[' + n + '] ' + kind + ' „' + label(el) + '“'; });
          const text = (document.body ? document.body.innerText : '').replace(/\\n{3,}/g, '\\n\\n').slice(0, \(maxText));
          return JSON.stringify({ title: document.title, url: location.href, text, list });
        })()
        """
        guard let raw = try? await webView.evaluateJavaScript(js) as? String,
              let data = raw.data(using: .utf8),
              let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return "Fehler: Seite ließ sich nicht lesen."
        }
        let text = (j["text"] as? String) ?? ""
        let list = (j["list"] as? [String]) ?? []
        title = j["title"] as? String ?? title
        var out = "Seite: \(title)\nURL: \(j["url"] as? String ?? "")\n"
        if text.lowercased().contains("captcha") || text.lowercased().contains("i'm not a robot") || text.lowercased().contains("ich bin kein roboter") {
            out += "HINWEIS: Die Seite verlangt eine Roboter-Prüfung. Bitte den Nutzer, den Browser zu öffnen (Globus oben) und sie selbst zu lösen.\n"
        }
        out += "Inhalt:\n\(text)\n"
        if !list.isEmpty { out += "Elemente (mit click/type über die Nummer ansprechen):\n" + list.joined(separator: "\n") }
        return out
    }

    // MARK: Handeln

    private static let risky = #"(?i)(kauf|bestell|bezahl|zahlungspflichtig|checkout|zur kasse|buchen|abschicken|absenden|senden|send|submit|buy|pay|order|purchase|delete|löschen|kündig|unsubscribe|abonnier|überweis|transfer|bestätigen|confirm)"#

    private func element(_ target: String) -> String {
        // Nummer → data-oskar, sonst sichtbarer Text
        let t = target.trimmingCharacters(in: CharacterSet(charactersIn: " []"))
        if Int(t) != nil { return "document.querySelector('[data-oskar=\"\(t)\"]')" }
        let esc = t.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "'", with: "\\'")
        return """
        ([...document.querySelectorAll('a, button, [role=button], [role=link], input[type=submit], input[type=button], summary, label')]
          .find(e => ((e.innerText || e.value || e.getAttribute('aria-label') || '').trim().toLowerCase().includes('\(esc.lowercased())'))))
        """
    }

    private func click(_ target: String) async -> String {
        guard !target.isEmpty else { return "Fehler: Was soll angeklickt werden? Nummer aus 'read' angeben." }
        let probe = "(() => { const e = \(element(target)); if (!e) return null; return (e.innerText || e.value || e.getAttribute('aria-label') || '').trim().slice(0, 80); })()"
        guard let label = try? await webView.evaluateJavaScript(probe) as? String else {
            return "Fehler: Element „\(target)“ nicht gefunden. Erst 'read' ausführen und die Nummer verwenden."
        }
        if label.range(of: Self.risky, options: .regularExpression) != nil {
            guard await confirm("OSKAR möchte im Browser auf „\(label)“ klicken (\(webView.url?.host() ?? "Webseite")).") else {
                return "Abgebrochen: Der Nutzer hat den Klick auf „\(label)“ nicht erlaubt."
            }
        }
        _ = try? await webView.evaluateJavaScript("(() => { const e = \(element(target)); e.scrollIntoView({block:'center'}); e.click(); return true; })()")
        await waitForLoad(timeout: 10)
        return "Geklickt: „\(label)“.\n" + (await describe(maxText: 2500, maxElements: 35))
    }

    private func type(_ target: String, text: String, submit: Bool) async -> String {
        guard !target.isEmpty else { return "Fehler: In welches Feld? Nummer aus 'read' angeben." }
        let info = "(() => { const e = \(element(target)); if (!e) return null; return (e.getAttribute('type') || e.tagName).toLowerCase(); })()"
        guard let type = try? await webView.evaluateJavaScript(info) as? String else {
            return "Fehler: Feld „\(target)“ nicht gefunden."
        }
        if type == "password" {
            showSheet = true
            return "Passwörter gibt OSKAR nie ein. Der Browser ist jetzt offen – bitte den Nutzer, sich selbst anzumelden."
        }
        let esc = text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "`", with: "\\`").replacingOccurrences(of: "$", with: "\\$")
        let js = """
        (() => { const e = \(element(target)); e.focus();
          const proto = e.tagName === 'TEXTAREA' ? HTMLTextAreaElement.prototype : HTMLInputElement.prototype;
          const setter = Object.getOwnPropertyDescriptor(proto, 'value');
          if (setter && setter.set && e.tagName !== 'SELECT') setter.set.call(e, `\(esc)`); else e.value = `\(esc)`;
          e.dispatchEvent(new Event('input', {bubbles: true})); e.dispatchEvent(new Event('change', {bubbles: true}));
          return e.form ? 'form' : 'noform'; })()
        """
        let hasForm = (try? await webView.evaluateJavaScript(js) as? String) == "form"
        if submit {
            let host = webView.url?.host() ?? "Webseite"
            // Suchfelder harmlos, alles andere bestätigen lassen
            let isSearch = type == "search" || target.lowercased().contains("such") || (webView.url?.absoluteString.contains("duckduckgo") ?? false)
            if !isSearch, !(await confirm("OSKAR möchte auf \(host) ein Formular mit „\(text.prefix(60))“ abschicken.")) {
                return "Eingetragen, aber nicht abgeschickt – der Nutzer hat es nicht erlaubt."
            }
            let sub = hasForm
                ? "(() => { const e = \(element(target)); e.form.requestSubmit ? e.form.requestSubmit() : e.form.submit(); })()"
                : "(() => { const e = \(element(target)); ['keydown','keypress','keyup'].forEach(t => e.dispatchEvent(new KeyboardEvent(t, {key:'Enter', code:'Enter', keyCode:13, bubbles:true}))); })()"
            _ = try? await webView.evaluateJavaScript(sub)
            await waitForLoad(timeout: 10)
            return "Eingetragen und abgeschickt.\n" + (await describe(maxText: 2500, maxElements: 35))
        }
        return "Eingetragen: „\(text)“."
    }

    // MARK: Rückfrage

    private func confirm(_ question: String) async -> Bool {
        if confirmContinuation != nil { return false }
        pendingConfirmation = question
        return await withCheckedContinuation { c in
            confirmContinuation = c
            // Ohne Antwort nach 90 s: nein
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(90))
                if self.confirmContinuation != nil { self.answer(false) }
            }
        }
    }

    func answer(_ ok: Bool) {
        pendingConfirmation = nil
        let c = confirmContinuation
        confirmContinuation = nil
        c?.resume(returning: ok)
    }
}
