import Foundation
import MapKit
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// Orte in der Nähe finden, Navigation starten und andere Apps mit einer Aktion öffnen.
/// Genutzt von den Werkzeugen `find_places`, `navigate` und `open_app` (alle Modelle).
@MainActor
enum AppLauncher {

    // MARK: Orte

    struct Place {
        let name: String
        let category: String
        let address: String
        let distanceKm: Double?
        let phone: String?
        let url: URL?
        let coordinate: CLLocationCoordinate2D
        let item: MKMapItem
    }

    /// Zuletzt gefundene Orte – `navigate` kann sie per Name oder Nummer ansprechen.
    private static var lastPlaces: [Place] = []
    private static var lastQuery = ""

    /// Sucht Orte in der Nähe (Apple-Karten-Daten, kein API-Schlüssel nötig), nach Entfernung sortiert.
    static func findPlaces(_ query: String, radiusKm: Double = 5) async -> String {
        guard let here = await LocationService.shared.current() else {
            return "Fehler: Standort nicht verfügbar – Ortungsdienste für OSKAR erlauben."
        }
        let req = MKLocalSearch.Request()
        req.naturalLanguageQuery = query
        lastQuery = query
        req.region = MKCoordinateRegion(center: here.coordinate, latitudinalMeters: radiusKm * 2000, longitudinalMeters: radiusKm * 2000)
        req.resultTypes = .pointOfInterest
        guard let res = try? await MKLocalSearch(request: req).start(), !res.mapItems.isEmpty else {
            return "Keine Treffer für „\(query)“ in der Nähe."
        }
        lastPlaces = res.mapItems.map { item in
            let loc = CLLocation(latitude: item.placemark.coordinate.latitude, longitude: item.placemark.coordinate.longitude)
            let pm = item.placemark
            let addr = [pm.thoroughfare.map { $0 + (pm.subThoroughfare.map { " " + $0 } ?? "") }, pm.locality].compactMap { $0 }.joined(separator: ", ")
            return Place(name: item.name ?? query, category: item.pointOfInterestCategory?.rawValue.replacingOccurrences(of: "MKPOICategory", with: "") ?? "",
                         address: addr, distanceKm: loc.distance(from: here) / 1000, phone: item.phoneNumber,
                         url: item.url, coordinate: pm.coordinate, item: item)
        }
        .sorted { ($0.distanceKm ?? 99) < ($1.distanceKm ?? 99) }
        .prefix(8).map { $0 }
        return "Gefunden (nach Entfernung):\n" + lastPlaces.enumerated().map { i, p in
            var s = "\(i + 1). \(p.name)"
            if let d = p.distanceKm { s += String(format: ", %.1f km", d) }
            if !p.address.isEmpty { s += ", \(p.address)" }
            if let u = p.url { s += ", Website \(u.absoluteString)" }
            return s
        }.joined(separator: "\n")
            + "\nBewertungen liefert die Suche nicht – bei „am besten“ ggf. mit dem browser nachsehen (z. B. „<Name> <Ort> Bewertungen“)."
    }

    /// Zeigt ausgewählte Orte aus der letzten Suche zusätzlich in Apple Karten an (mehrere Stecknadeln).
    /// `numbers`: z. B. „1, 3, 5“ – leer oder „alle“ zeigt alle Treffer.
    static func showPlaces(_ numbers: String) -> String {
        guard !lastPlaces.isEmpty else { return "Fehler: Erst mit find_places suchen." }
        let picked: [Place]
        let nums = numbers.components(separatedBy: CharacterSet.decimalDigits.inverted).compactMap(Int.init)
            .filter { (1...lastPlaces.count).contains($0) }
        picked = nums.isEmpty ? lastPlaces : nums.map { lastPlaces[$0 - 1] }
        BackgroundSpeech.hold() // Antwort trotz App-Wechsel noch vorlesen
        // Google Maps gewählt: Suche in der Nähe (Google kann per Link nur einen Ort bzw. eine Suche zeigen)
        if AppAction.mapDisplay.choice == "google", canOpen("comgooglemaps://") {
            let q = picked.count == 1 ? "\(picked[0].name), \(picked[0].address)" : lastQuery
            let enc = q.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? q
            let c = picked[0].coordinate
            Task { await open("comgooglemaps://?q=\(enc)&center=\(c.latitude),\(c.longitude)&zoom=15") }
            return "In Google Maps angezeigt: " + picked.map(\.name).joined(separator: ", ") + "."
        }
        let ok = MKMapItem.openMaps(with: picked.map(\.item), launchOptions: nil)
        return ok ? "In Karten angezeigt: " + picked.map(\.name).joined(separator: ", ") + "."
                  : "Fehler: Karten ließ sich nicht öffnen."
    }

    // MARK: Navigation

    /// Startet die Navigation. `destination`: Nummer aus `find_places`, Ortsname oder Adresse.
    static func navigate(to destination: String, app requested: String = "auto", mode: String = "driving") async -> String {
        // Ohne ausdrücklichen Wunsch die in den Einstellungen gewählte App
        let app = requested == "auto" ? AppAction.navigation.choice : requested
        let d = destination.trimmingCharacters(in: .whitespaces)
        var place: Place?
        if let n = Int(d), (1...lastPlaces.count).contains(n) { place = lastPlaces[n - 1] }
        else { place = lastPlaces.first { $0.name.localizedCaseInsensitiveContains(d) || d.localizedCaseInsensitiveContains($0.name) } }

        let target = place.map { "\($0.name), \($0.address)" } ?? d
        let enc = target.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? target
        let coords = place.map { "\($0.coordinate.latitude),\($0.coordinate.longitude)" }
        let gMode = ["walking": "walking", "transit": "transit", "bicycling": "bicycling"][mode] ?? "driving"
        let aMode = ["walking": "w", "transit": "r", "bicycling": "b"][mode] ?? "d"

        if app == "waze", canOpen("waze://") {
            let dest = place.map { "ll=\($0.coordinate.latitude),\($0.coordinate.longitude)" } ?? "q=\(enc)"
            _ = await open("waze://?\(dest)&navigate=yes")
            return "Navigation in Waze gestartet: \(place?.name ?? d)."
        }
        let wantsGoogle = app == "google" || app == "auto" || app == "waze"
        if wantsGoogle, canOpen("comgooglemaps://") {
            let dest = coords ?? enc
            _ = await open("comgooglemaps://?daddr=\(dest)&directionsmode=\(gMode)")
            return "Navigation in Google Maps gestartet: \(place?.name ?? d)."
        }
        if app == "google" {
            // Google Maps im Browser/Universal Link, falls die App fehlt
            _ = await open("https://www.google.com/maps/dir/?api=1&destination=\(coords ?? enc)&travelmode=\(gMode)")
            return "Google-Maps-Route geöffnet: \(place?.name ?? d)."
        }
        let ll = coords.map { "&daddr=\($0)" } ?? "&daddr=\(enc)"
        _ = await open("maps://?dirflg=\(aMode)\(ll)")
        return "Navigation in Apple Karten gestartet: \(place?.name ?? d)."
    }

    // MARK: Apps

    /// Bekannte Apps mit Link-Schema. `%@` wird durch den (kodierten) Text ersetzt.
    static let catalog: [String: (scheme: String, action: String?)] = [
        "google maps": ("comgooglemaps://", "comgooglemaps://?q=%@"),
        "apple karten": ("maps://", "maps://?q=%@"),
        "karten": ("maps://", "maps://?q=%@"),
        "whatsapp": ("whatsapp://", "whatsapp://send?text=%@"),
        "telegram": ("tg://", "tg://msg?text=%@"),
        "nachrichten": ("sms:", "sms:&body=%@"),
        "telefon": ("tel:", "tel:%@"),
        "facetime": ("facetime:", "facetime:%@"),
        "mail": ("mailto:", "mailto:?body=%@"),
        "youtube": ("youtube://", "youtube://results?search_query=%@"),
        "spotify": ("spotify:", "spotify:search:%@"),
        "instagram": ("instagram://", "instagram://user?username=%@"),
        "uber": ("uber://", "uber://?action=setPickup&pickup=my_location&dropoff[formatted_address]=%@"),
        "db navigator": ("dbnavigator://", nil),
        "waze": ("waze://", "waze://?q=%@&navigate=yes"),
        "freenow": ("freenow://", nil),
        "bolt": ("bolt://", nil),
        "netflix": ("nflx://", nil),
        "kalender": ("calshow:", nil),
        "fotos": ("photos-redirect://", nil),
        "notizen": ("mobilenotes://", nil),
        "einstellungen": ("app-settings:", nil),
        "safari": ("https://", "https://www.google.com/search?q=%@"),
    ]

    /// Öffnet eine App, optional mit Aktion/Text (z. B. Suchbegriff, Nachricht, Telefonnummer).
    static func openApp(_ name: String, text: String?) async -> String {
        let key = name.lowercased().trimmingCharacters(in: .whitespaces)
        guard let entry = catalog[key] ?? catalog.first(where: { key.contains($0.key) || $0.key.contains(key) })?.value else {
            return "Fehler: „\(name)“ kenne ich nicht direkt. Bekannt: \(catalog.keys.sorted().joined(separator: ", ")). Alternativ open_url mit dem Link-Schema der App oder den browser nutzen."
        }
        var url = entry.scheme
        if let t = text, !t.isEmpty, let action = entry.action {
            let enc = t.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? t
            url = action.replacingOccurrences(of: "%@", with: enc)
        }
        #if os(iOS)
        if !url.hasPrefix("http"), !canOpen(entry.scheme) {
            return "Fehler: \(name) ist auf diesem Gerät nicht installiert."
        }
        #endif
        return await open(url) ? "\(name.capitalized) geöffnet." : "Fehler: \(name) ließ sich nicht öffnen."
    }

    // MARK: Hilfen

    static func canOpen(_ scheme: String) -> Bool {
        guard let u = URL(string: scheme) else { return false }
        #if os(iOS)
        return UIApplication.shared.canOpenURL(u)
        #else
        return NSWorkspace.shared.urlForApplication(toOpen: u) != nil
        #endif
    }

    @discardableResult
    static func open(_ string: String) async -> Bool {
        guard let u = URL(string: string) else { return false }
        #if os(iOS)
        // OSKAR wach halten, damit die Antwort nach dem App-Wechsel noch gesprochen wird
        BackgroundSpeech.hold()
        return await UIApplication.shared.open(u)
        #else
        return NSWorkspace.shared.open(u)
        #endif
    }
}
