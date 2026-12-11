import Foundation
#if os(macOS)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif

/// Englische Wörter in deutschen Sätzen so umschreiben, dass eine deutsche Stimme sie englisch ausspricht.
/// Erkennung: Die Rechtschreibprüfung kennt das Wort auf Englisch, aber nicht auf Deutsch.
/// Häufige Begriffe stehen mit genauer Aussprache im Wörterbuch (`Pronunciation.builtIn`), der Rest wird nach Regeln umgeschrieben.

@MainActor
enum Anglicisms {
    private static var cache: [String: String?] = [:]

    /// Ersetzt erkannte englische Wörter im Text (Wörterbuch-Begriffe bleiben für `Pronunciation.prepare`).
    static func apply(_ text: String) -> String {
        let known = Set((Array(Pronunciation.builtIn.keys) + Pronunciation.entries.map(\.word)).map { $0.lowercased() })
        guard let re = try? NSRegularExpression(pattern: #"(?<![\p{L}\d-])[A-Za-z][a-z]{1,}(?:'[a-z]+)?(?![\p{L}\d])"#) else { return text }
        let ns = text as NSString
        var out = ""
        var last = 0
        for m in re.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let word = ns.substring(with: m.range)
            out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
            if !known.contains(word.lowercased()), let spoken = englishSpelling(word) { out += spoken } else { out += word }
            last = m.range.location + m.range.length
        }
        return out + ns.substring(from: last)
    }

    /// Deutsche Umschrift, falls das Wort englisch (und nicht deutsch) ist – sonst nil.
    static func englishSpelling(_ word: String) -> String? {
        let key = word.lowercased()
        if let c = cache[key] { return c }
        var result: String?
        if key.count >= 3, isWord(word, "en"), englishPattern(key) || (!isWord(word, "de") && !isWord(key, "de")) {
            let r = respell(key)
            result = word.first!.isUppercase ? r.prefix(1).uppercased() + r.dropFirst() : r
        }
        cache[key] = result
        return result
    }

    /// Buchstabenfolgen, die in deutschen Erbwörtern praktisch nicht vorkommen (Download, Release, Cloud, Display …).
    static func englishPattern(_ w: String) -> Bool {
        w.range(of: #"(?<!c)sh|ea|ou|ow|oa|ay|ey$|oy|aw|ew|igh|c[aou]|c$|[^aeiou]y$|^y|wor|ture$|tion$"#,
                options: .regularExpression) != nil
    }

    private static func isWord(_ w: String, _ lang: String) -> Bool {
        #if os(macOS)
        let checker = NSSpellChecker.shared
        guard let l = checker.availableLanguages.first(where: { $0 == lang || $0.hasPrefix(lang + "_") }) else { return false }
        let r = checker.checkSpelling(of: w, startingAt: 0, language: l, wrap: false, inSpellDocumentWithTag: 0, wordCount: nil)
        return r.location == NSNotFound
        #elseif canImport(UIKit)
        guard let l = UITextChecker.availableLanguages.first(where: { $0 == lang || $0.hasPrefix(lang + "_") || $0.hasPrefix(lang + "-") }) else { return false }
        let r = UITextChecker().rangeOfMisspelledWord(in: w, range: NSRange(location: 0, length: (w as NSString).length),
                                                      startingAt: 0, wrap: false, language: l)
        return r.location == NSNotFound
        #else
        return false
        #endif
    }

    /// Englische Schreibung → deutsch lesbare Lautung (Annäherung, z. B. „download“ → „daunloud“, „bug“ → „bag“).
    static func respell(_ w: String) -> String {
        // Großbuchstaben = schon umgeschrieben (Eingabe ist klein) – spätere Regeln fassen sie nicht mehr an.
        var t = w
        let rules: [(String, String)] = [
            (#"'s$"#, "s"), (#"'"#, ""),
            (#"tion$"#, "SCHN"), (#"sion$"#, "SCHN"), (#"ture$"#, "TSCHER"),
            (#"ough$"#, "OH"), (#"ought"#, "OHT"), (#"igh"#, "EI"), (#"dge$"#, "DSCH"),
            (#"tch"#, "TSCH"), (#"sh"#, "SCH"), (#"ch"#, "TSCH"), (#"ph"#, "F"), (#"th"#, "S"), (#"qu"#, "KW"),
            (#"c(?=[eiy])"#, "S"), (#"ck"#, "CK"), (#"c"#, "K"),
            (#"oi"#, "EU"), (#"oy"#, "EU"), (#"aw"#, "OH"), (#"au"#, "OH"), (#"ew"#, "JU"),
            // langes Vokal-„e“ am Ende: make → mehk, time → teim, home → hohm, use → jus, these → ties
            (#"a([b-df-hj-np-tv-zSK])e$"#, "EH$1"), (#"i([b-df-hj-np-tv-zSK])e$"#, "EI$1"), (#"o([b-df-hj-np-tv-zSK])e$"#, "OH$1"),
            (#"u([b-df-hj-np-tv-zSK])e$"#, "JU$1"), (#"e([b-df-hj-np-tv-zSK])e$"#, "IE$1"), (#"y([b-df-hj-np-tv-zSK])e$"#, "EI$1"),
            (#"([^aeiou])le$"#, "$1EL"), (#"([^aeiou])re$"#, "$1ER"),
            (#"ee"#, "IE"), (#"ea"#, "IE"), (#"oo"#, "UH"), (#"ou"#, "AU"), (#"ow$"#, "OU"), (#"ow"#, "AU"),
            (#"oa"#, "OH"), (#"ay"#, "EI"), (#"ai"#, "EH"), (#"ey$"#, "I"), (#"ue$"#, "U"),
            (#"wor"#, "WÖR"), (#"(ir|ur|ear)(?=[^aeiou]|$)"#, "ÖR"),
            (#"^j"#, "DSCH"), (#"j"#, "DSCH"), (#"x"#, "KS"), (#"z"#, "S"), (#"v"#, "W"),
            // kurze Vokale in geschlossenen Silben: bug → bag, app → äpp
            (#"u(?=[b-df-hj-np-tv-z]{1,2}(?:$|[^a-z]|[b-df-hj-np-tv-z]))"#, "A"),
            (#"u(?=[bdfgklmnpstz]$|CK)"#, "A"),
            (#"a(?=CK|[bdfgklmnpst]{1,2}(?:$|[^aeiouyr]))"#, "Ä"),
            (#"^y"#, "J"), (#"y$"#, "I"), (#"y"#, "EI"), (#"e$"#, ""),
        ]
        for (p, r) in rules { t = t.replacingOccurrences(of: p, with: r, options: .regularExpression) }
        return t.lowercased()
    }
}
