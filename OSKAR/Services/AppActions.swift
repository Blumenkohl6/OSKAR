import Foundation

/// Welche App für welche Aktion genutzt wird (Einstellungen → Apps für Aktionen).
enum AppAction: String, CaseIterable, Identifiable {
    case navigation, mapDisplay, messages, calls, rides, web

    var id: String { rawValue }

    var title: String {
        switch self {
        case .navigation: "Navigation"
        case .mapDisplay: "Orte auf der Karte zeigen"
        case .messages: "Nachrichten schreiben"
        case .calls: "Anrufen"
        case .rides: "Fahrt bestellen"
        case .web: "Im Internet nachsehen"
        }
    }

    var symbol: String {
        switch self {
        case .navigation: "arrow.triangle.turn.up.right.diamond"
        case .mapDisplay: "map"
        case .messages: "message"
        case .calls: "phone"
        case .rides: "car"
        case .web: "globe"
        }
    }

    /// Auswahl: (Kennung, Anzeigename, Link-Schema zum Prüfen, ob installiert; nil = immer da)
    var options: [(id: String, label: String, scheme: String?)] {
        switch self {
        case .navigation:
            [("auto", "Automatisch (Google Maps, sonst Karten)", nil), ("google", "Google Maps", "comgooglemaps://"),
             ("apple", "Apple Karten", nil), ("waze", "Waze", "waze://")]
        case .mapDisplay:
            [("apple", "Apple Karten (alle Treffer als Stecknadeln)", nil), ("google", "Google Maps (Suche in der Nähe)", "comgooglemaps://")]
        case .messages:
            [("whatsapp", "WhatsApp", "whatsapp://"), ("nachrichten", "Nachrichten (iMessage/SMS)", nil), ("telegram", "Telegram", "tg://")]
        case .calls:
            [("telefon", "Telefon", nil), ("whatsapp", "WhatsApp", "whatsapp://"), ("facetime", "FaceTime", "facetime://")]
        case .rides:
            [("uber", "Uber", "uber://"), ("freenow", "FREENOW", "freenow://"), ("bolt", "Bolt", "bolt://")]
        case .web:
            [("oskar", "OSKARs eigener Browser", nil), ("safari", "Safari", nil)]
        }
    }

    var defaultChoice: String { options[0].id }

    var choice: String {
        get { UserDefaults.standard.string(forKey: "appAction.\(rawValue)") ?? defaultChoice }
        nonmutating set { UserDefaults.standard.set(newValue, forKey: "appAction.\(rawValue)") }
    }

    var choiceLabel: String { options.first { $0.id == choice }?.label ?? choice }

    /// Für den System-Prompt: welche Apps der Nutzer bevorzugt.
    static var promptLine: String {
        "Bevorzugte Apps des Nutzers: " + allCases.map { "\($0.title): \($0.choiceLabel)" }.joined(separator: "; ")
            + ". Nutze für diese Aktionen genau diese Apps (open_app mit dem App-Namen), außer der Nutzer nennt ausdrücklich eine andere."
    }
}
