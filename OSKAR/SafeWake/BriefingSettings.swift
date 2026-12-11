import Foundation

/// Was ins Morning Briefing kommt. Standard: alles an (so wie bisher).
enum BriefingPart: String, CaseIterable, Identifiable {
    case events, travel, weather, reminders, news, occasion, outro
    var id: String { rawValue }

    var title: String {
        switch self {
        case .events: "Termine"
        case .travel: "Wann du losmusst"
        case .weather: "Wetter und Kleidungstipp"
        case .reminders: "Erinnerungen von heute"
        case .news: "Nachrichten"
        case .occasion: "Besondere Anlässe"
        case .outro: "Motivierender Abschluss"
        }
    }
    var detail: String {
        switch self {
        case .events: "Erster Termin und in wie viel Zeit er beginnt"
        case .travel: "„Mach dich in etwa … Minuten auf den Weg“ – braucht Termine mit Ort"
        case .weather: "Temperatur, Regen und was du anziehen solltest"
        case .reminders: "Nur Erinnerungen, die für heute geplant sind"
        case .news: "Die wichtigsten Schlagzeilen (tagesschau.de bzw. BBC)"
        case .occasion: "Geburtstag, Feiertage, Advent …"
        case .outro: "Ein kurzer Satz zum Start in den Tag"
        }
    }
    var symbol: String {
        switch self {
        case .events: "calendar"
        case .travel: "car"
        case .weather: "cloud.sun"
        case .reminders: "checklist"
        case .news: "newspaper"
        case .occasion: "gift"
        case .outro: "sparkles"
        }
    }
}

/// Form des Morning Briefings.
enum BriefingFormat: String, CaseIterable, Identifiable {
    case classic, radio
    var id: String { rawValue }
    var label: String {
        switch self {
        case .classic: "Kurzes Briefing"
        case .radio: "Radio-Stil"
        }
    }
}

/// Musik nach dem Briefing.
enum BriefingMusic: String, CaseIterable, Identifiable {
    case auto, fixed, none
    var id: String { rawValue }
    var label: String {
        switch self {
        case .auto: "Passend zum Tag"
        case .fixed: "Fester Song / Playlist"
        case .none: "Keine Musik"
        }
    }
}

extension Prefs {
    static func briefingIncludes(_ p: BriefingPart) -> Bool {
        // Nachrichten standardmäßig nur in der Radioshow
        UserDefaults.standard.object(forKey: "brief.\(p.rawValue)") as? Bool ?? (p != .news || briefingFormat == .radio)
    }
    static var briefingFormat: BriefingFormat {
        UserDefaults.standard.string(forKey: "brief.format").flatMap(BriefingFormat.init) ?? .classic
    }
    static var briefingMusic: BriefingMusic {
        UserDefaults.standard.string(forKey: "brief.music").flatMap(BriefingMusic.init) ?? .auto
    }
    /// Fester Song oder Playlist: Suchbegriff oder Spotify-Link.
    static var briefingMusicQuery: String {
        (UserDefaults.standard.string(forKey: "brief.musicQuery") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }
    static var briefingMusicKind: SpotifyService.PlayKind {
        UserDefaults.standard.string(forKey: "brief.musicKind").flatMap(SpotifyService.PlayKind.init) ?? .track
    }
}
