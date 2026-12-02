import Foundation

/// Was den heutigen Tag besonders macht: Jahreszeit, Feiertage, Anlässe, Wochenende.
/// Wird ausgerechnet statt dem Modell überlassen, damit auch das kleine lokale Modell
/// zuverlässig weiß, dass z. B. heute Muttertag oder Osterzeit ist.
enum DayContext {
    static var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = .current
        return c
    }

    /// Meteorologische Jahreszeit (Nordhalbkugel).
    static func season(_ date: Date = Date()) -> String {
        switch calendar.component(.month, from: date) {
        case 3, 4, 5: return "Frühling"
        case 6, 7, 8: return "Sommer"
        case 9, 10, 11: return "Herbst"
        default: return "Winter"
        }
    }

    /// Anlässe heute, wichtigste zuerst. Leer an gewöhnlichen Tagen.
    static func occasions(_ date: Date = Date()) -> [String] {
        let cal = calendar
        let day = cal.startOfDay(for: date)
        let y = cal.component(.year, from: day), m = cal.component(.month, from: day), d = cal.component(.day, from: day)
        let weekday = cal.component(.weekday, from: day) // 1 = Sonntag
        let easter = easterSunday(year: y)
        let fromEaster = cal.dateComponents([.day], from: easter, to: day).day ?? 999
        var list: [String] = []

        // Bewegliche Feste rund um Ostern
        switch fromEaster {
        case -52: list.append("Weiberfastnacht (Karneval)")
        case -48: list.append("Rosenmontag (Karneval)")
        case -47: list.append("Faschingsdienstag (Karneval)")
        case -46: list.append("Aschermittwoch")
        case -3: list.append("Gründonnerstag (Osterzeit)")
        case -2: list.append("Karfreitag (Osterzeit)")
        case -1: list.append("Karsamstag (Osterzeit)")
        case 0: list.append("Ostersonntag")
        case 1: list.append("Ostermontag")
        case 39: list.append("Christi Himmelfahrt und Vatertag")
        case 49: list.append("Pfingstsonntag")
        case 50: list.append("Pfingstmontag")
        default: break
        }
        if (-7)...(-4) ~= fromEaster { list.append("Woche vor Ostern (Osterzeit)") }

        // Muttertag: zweiter Sonntag im Mai
        if m == 5, weekday == 1, (8...14) ~= d { list.append("Muttertag") }

        // Advent: die vier Sonntage vor dem 25. Dezember
        if let advent = adventNumber(day) { list.append("\(advent). Advent") }

        switch (m, d) {
        case (1, 1): list.append("Neujahr")
        case (1, 6): list.append("Heilige Drei Könige")
        case (2, 14): list.append("Valentinstag")
        case (3, 20), (3, 21): list.append("Frühlingsanfang")
        case (4, 1): list.append("1. April (Aprilscherze)")
        case (5, 1): list.append("Tag der Arbeit / Maifeiertag")
        case (6, 21): list.append("Sommeranfang, längster Tag des Jahres")
        case (9, 22), (9, 23): list.append("Herbstanfang")
        case (10, 3): list.append("Tag der Deutschen Einheit")
        case (10, 31): list.append("Halloween")
        case (11, 1): list.append("Allerheiligen")
        case (11, 11): list.append("Sankt Martin (und Karnevalsbeginn um 11:11)")
        case (12, 6): list.append("Nikolaus")
        case (12, 21): list.append("Winteranfang, kürzester Tag des Jahres")
        case (12, 24): list.append("Heiligabend")
        case (12, 25): list.append("1. Weihnachtsfeiertag")
        case (12, 26): list.append("2. Weihnachtsfeiertag")
        case (12, 31): list.append("Silvester")
        default: break
        }

        // Längere Zeiträume, nachrangig
        if m == 12, d <= 23 { list.append("Adventszeit / Vorweihnachtszeit") }
        if m == 12, (27...30) ~= d { list.append("Zwischen den Jahren") }
        if m == 10, d >= 24, d < 31 { list.append("Woche vor Halloween") }

        if let bday = Prefs.birthday, cal.component(.month, from: bday) == m, cal.component(.day, from: bday) == d {
            list.insert("Geburtstag des Nutzers", at: 0)
        }
        return list
    }

    static func weekdayMood(_ date: Date = Date()) -> String? {
        switch calendar.component(.weekday, from: date) {
        case 6: return "Freitag – das Wochenende steht vor der Tür"
        case 7: return "Samstag – Wochenende"
        case 1: return "Sonntag – Wochenende"
        case 2: return "Montag – Wochenstart"
        default: return nil
        }
    }

    /// Eine Zeile für den Kontext jeder Anfrage, z. B. „Jahreszeit: Winter; Anlass: 1. Advent“.
    static func line(_ date: Date = Date()) -> String {
        var parts = ["Jahreszeit: \(season(date))"]
        let occ = occasions(date)
        if !occ.isEmpty { parts.append("Anlass: " + occ.joined(separator: ", ")) }
        if let w = weekdayMood(date) { parts.append(w) }
        return parts.joined(separator: "; ")
    }

    // MARK: - Berechnung

    /// Ostersonntag nach der gregorianischen Osterformel (Meeus/Jones/Butcher).
    static func easterSunday(year y: Int) -> Date {
        let a = y % 19, b = y / 100, c = y % 100
        let d = b / 4, e = b % 4, f = (b + 8) / 25, g = (b - f + 1) / 3
        let h = (19 * a + b - d - g + 15) % 30
        let i = c / 4, k = c % 4
        let l = (32 + 2 * e + 2 * i - h - k) % 7
        let m = (a + 11 * h + 22 * l) / 451
        let month = (h + l - 7 * m + 114) / 31
        let day = (h + l - 7 * m + 114) % 31 + 1
        return calendar.date(from: DateComponents(year: y, month: month, day: day))!
    }

    /// 1–4, wenn der Tag ein Adventssonntag ist.
    private static func adventNumber(_ day: Date) -> Int? {
        let cal = calendar
        guard cal.component(.weekday, from: day) == 1 else { return nil }
        let y = cal.component(.year, from: day)
        let christmas = cal.date(from: DateComponents(year: y, month: 12, day: 25))!
        let weeks = (cal.dateComponents([.day], from: day, to: christmas).day ?? 0)
        guard weeks > 0, weeks <= 28 else { return nil }
        return 4 - (weeks - 1) / 7
    }
}
