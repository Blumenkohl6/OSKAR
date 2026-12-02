import Foundation
import CoreLocation
import MapKit

/// Einmalige Standortabfrage per async/await.
@MainActor
final class LocationService: NSObject, CLLocationManagerDelegate {
    static let shared = LocationService()
    private let manager = CLLocationManager()
    private var waiters: [CheckedContinuation<CLLocation?, Never>] = []
    /// Letzter bekannter Standort – wird gespeichert, damit das Wetter auch im Hintergrund
    /// (Wecker bei gesperrtem Gerät, wo es keinen frischen Standort gibt) funktioniert.
    private(set) var last: CLLocation? {
        didSet {
            guard let last else { return }
            UserDefaults.standard.set([last.coordinate.latitude, last.coordinate.longitude], forKey: "lastLocation")
        }
    }
    private var saved: CLLocation? {
        guard let a = UserDefaults.standard.array(forKey: "lastLocation") as? [Double], a.count == 2 else { return nil }
        return CLLocation(latitude: a[0], longitude: a[1])
    }

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyKilometer
    }

    func current() async -> CLLocation? {
        if let last, last.timestamp.timeIntervalSinceNow > -600 { return last }
        if manager.authorizationStatus == .notDetermined { manager.requestWhenInUseAuthorization() }
        return await withCheckedContinuation { cont in
            waiters.append(cont)
            manager.requestLocation()
            // Timeout, damit das Briefing nie am Standort hängt
            Task { try? await Task.sleep(for: .seconds(8)); self.finish(self.last ?? self.saved) }
        }
    }

    private func finish(_ loc: CLLocation?) {
        let w = waiters; waiters.removeAll()
        w.forEach { $0.resume(returning: loc) }
    }

    nonisolated func locationManager(_ m: CLLocationManager, didUpdateLocations locs: [CLLocation]) {
        Task { @MainActor in self.last = locs.last; self.finish(locs.last) }
    }
    nonisolated func locationManager(_ m: CLLocationManager, didFailWithError error: Error) {
        Task { @MainActor in self.finish(self.last ?? self.saved) }
    }
    nonisolated func locationManagerDidChangeAuthorization(_ m: CLLocationManager) {
        Task { @MainActor in
            if !self.waiters.isEmpty { self.manager.requestLocation() }
        }
    }
}

struct WeatherReport: Codable, Sendable {
    let temperatureNow: Double
    let feelsLike: Double
    let conditionNow: String
    let windKmh: Double
    let tempMin: Double
    let tempMax: Double
    let precipitationChanceMax: Int
    let uvIndexMax: Double
    /// Stündlich für die nächsten 12 h: "08:00 6°C 20% Regen"
    let nextHours: [String]
}

/// Wetter über Open-Meteo (kostenlos, kein API-Key). WeatherKit wäre die Apple-Alternative,
/// erfordert aber einen kostenpflichtigen Developer-Account + Entitlement.
enum WeatherService {
    static func report(for location: CLLocation) async throws -> WeatherReport {
        // Auf ~1 km gerundet – genauer muss der Wetterdienst es nicht wissen.
        let lat = (location.coordinate.latitude * 100).rounded() / 100
        let lon = (location.coordinate.longitude * 100).rounded() / 100
        var c = URLComponents(string: "https://api.open-meteo.com/v1/forecast")!
        c.queryItems = [
            .init(name: "latitude", value: "\(lat)"),
            .init(name: "longitude", value: "\(lon)"),
            .init(name: "current", value: "temperature_2m,apparent_temperature,weather_code,wind_speed_10m"),
            .init(name: "hourly", value: "temperature_2m,precipitation_probability,weather_code"),
            .init(name: "daily", value: "temperature_2m_max,temperature_2m_min,precipitation_probability_max,uv_index_max"),
            .init(name: "timezone", value: "auto"),
            .init(name: "forecast_days", value: "2"),
        ]
        let (data, _) = try await URLSession.shared.data(from: c.url!)
        let j = try JSON.parse(data)
        let cur = j["current"], daily = j["daily"], hourly = j["hourly"]

        var hours: [String] = []
        if let times = hourly?["time"]?.array, let temps = hourly?["temperature_2m"]?.array,
           let rain = hourly?["precipitation_probability"]?.array, let codes = hourly?["weather_code"]?.array {
            let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd'T'HH:mm"
            let now = Date()
            for i in times.indices {
                guard let ts = times[i].string, let d = f.date(from: ts),
                      d > now.addingTimeInterval(-3600), d < now.addingTimeInterval(12 * 3600) else { continue }
                hours.append("\(ts.suffix(5)) \(Int(temps[i].double ?? 0))°C \(rain[i].int ?? 0)% Regen, \(describe(codes[i].int ?? 0))")
            }
        }
        return WeatherReport(
            temperatureNow: cur?["temperature_2m"]?.double ?? 0,
            feelsLike: cur?["apparent_temperature"]?.double ?? 0,
            conditionNow: describe(cur?["weather_code"]?.int ?? 0),
            windKmh: cur?["wind_speed_10m"]?.double ?? 0,
            tempMin: daily?["temperature_2m_min"]?.array?.first?.double ?? 0,
            tempMax: daily?["temperature_2m_max"]?.array?.first?.double ?? 0,
            precipitationChanceMax: daily?["precipitation_probability_max"]?.array?.first?.int ?? 0,
            uvIndexMax: daily?["uv_index_max"]?.array?.first?.double ?? 0,
            nextHours: hours
        )
    }

    /// WMO-Wettercodes → Klartext
    static func describe(_ code: Int) -> String {
        switch code {
        case 0: return "klar"
        case 1, 2: return "teils bewölkt"
        case 3: return "bedeckt"
        case 45, 48: return "Nebel"
        case 51...57: return "Nieselregen"
        case 61...67: return "Regen"
        case 71...77: return "Schnee"
        case 80...82: return "Regenschauer"
        case 85, 86: return "Schneeschauer"
        case 95...99: return "Gewitter"
        default: return "unbekannt"
        }
    }
}

/// Fahrzeit zu einem Termin-Ort über MapKit.
enum TravelService {
    static func travelMinutes(to address: String, from location: CLLocation) async -> Int? {
        guard !address.isEmpty else { return nil }
        let search = MKLocalSearch.Request()
        search.naturalLanguageQuery = address
        search.region = MKCoordinateRegion(center: location.coordinate, latitudinalMeters: 100_000, longitudinalMeters: 100_000)
        guard let item = try? await MKLocalSearch(request: search).start().mapItems.first else { return nil }
        let req = MKDirections.Request()
        req.source = MKMapItem(placemark: MKPlacemark(coordinate: location.coordinate))
        req.destination = item
        req.transportType = .automobile
        guard let eta = try? await MKDirections(request: req).calculateETA() else { return nil }
        return Int((eta.expectedTravelTime / 60).rounded())
    }
}
