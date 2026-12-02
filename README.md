# OSKAR – Orchestrated System for Knowledge, Automation & Reasoning

Persönlicher KI-Assistent für iPhone, iPad und Mac. Native SwiftUI-Multiplatform-App mit drei austauschbaren Gehirnen:

| Gehirn | Wo es läuft | Voraussetzung |
|---|---|---|
| **Apple Intelligence** (Foundation Models) | auf dem Gerät, offline, kostenlos | iOS/iPadOS/macOS 26, iPhone 15 Pro oder neuer bzw. M-Chip, Apple Intelligence aktiviert |
| **KIT KI-Toolbox** | KIT-Server, OpenAI-kompatibel | KIT-Netz oder VPN, API-Key aus dem Toolbox-Konto |
| **Claude Opus 5.5** | Anthropic-Cloud | Anthropic-API-Key |

Im Modus „Automatisch“ probiert OSKAR lokal → KIT → Claude und springt beim Ausfall zum nächsten. Mac-Bildschirmsteuerung braucht Bildverständnis und geht daher zuerst an Claude.

## Starten

1. Einmalig `./Tools/fetch-thorsten.sh` ausführen: lädt die Offline-Stimme „Thorsten“ (Piper, CC0) und sherpa-onnx (Apache 2.0) nach `Vendor/` (~270 MB, nicht im Git).
2. `OSKAR.xcodeproj` in Xcode 26 öffnen.
3. Unter *Signing & Capabilities* dein Team wählen (für echte Geräte).
4. Ziel wählen (iPhone, iPad oder „My Mac“) → Run.
5. In den Einstellungen mindestens ein Gehirn einrichten (Apple Intelligence braucht nichts, sobald es auf dem Gerät aktiv ist).
6. Debug-Builds: langer Druck auf den Schwarm schaltet die Bewegungsmodi durch.

> Hinweis: Das Projekt liegt im iCloud-synchronisierten `Documents`-Ordner. Baue nicht mit `-derivedDataPath` in den Projektordner – codesign scheitert an iCloud-Dateiattributen. Xcodes Standard-DerivedData funktioniert.

## Aufbau

| Ordner | Inhalt |
|---|---|
| `OSKAR/Swarm` | 3D-Partikelschwarm (560 Kügelchen, perspektivisch, additiv geblendet). Modi: idle, listening, thinking, speaking – weich überblendet, mit driftender „Stimmung“, damit keine Bewegung exakt wiederkehrt. |
| `OSKAR/Agent` | `Assistant` (Routing + Fallback), `LocalAgent` (Apple Foundation Models), `KitToolboxAgent` (OpenAI-kompatibel), `OskarAgent` (Claude, roher HTTP-Zugriff). Alle teilen sich dieselben Werkzeuge aus `ToolBox`. |
| `OSKAR/Services` | Kalender + Erinnerungen (EventKit), Standort, Wetter (Open-Meteo, ohne Key), Fahrzeit (MapKit), Spotify. |
| `OSKAR/Voice` | Sprachausgabe (beste installierte Apple-Stimme, DE/EN automatisch erkannt) und Spracherkennung (on-device, Ende nach Sprechpause). |
| `OSKAR/SafeWake` | Morgenbriefing (strukturierte Claude-Ausgabe: Text + Songwahl), AlarmKit-Wecker, Kurzbefehl „Morning Briefing starten“, SafeWake-Aufstehkontrolle. |
| `OSKAR/Mac` | Computersteuerung auf dem Mac: Screenshot (ScreenCaptureKit), Klick/Tippen/Tasten (CGEvent), Apps öffnen, AppleScript. |
| `OSKAR/UI` | Hauptansicht, Einstellungen, Morning-Briefing-Konfiguration. |

## Funktionen

- **Chat & Sprachmodus**: Tippen, Mikrofon-Taste (einmal sprechen) oder Wellen-Taste (Dauergespräch: hören → denken → sprechen). Tippen auf den Schwarm startet ebenfalls das Zuhören. „Stopp“ oder „Danke OSKAR“ beendet den Sprachmodus.
- **Werkzeuge**: Termine lesen/anlegen, Erinnerungen lesen/anlegen, Wetter, Fahrzeit, Musik, URLs öffnen; auf dem Mac zusätzlich volle Bedienung (in den Einstellungen freischalten).
- **Morning Briefing**: AlarmKit-Wecker (iOS 26+) mit Taste „Briefing“ → OSKAR erzählt den ersten Termin und in wie viel Zeit er beginnt, wann du losmusst, Wetter mit Kleidungstipp, Erinnerungen → spielt danach einen zum Tag passenden Song (Dezember → Weihnachtssong usw.). Wiederholungen werden vermieden.
- **SafeWake** (optional): prüft nach dem Wecker anhand von Schritten, Gehen, Entsperren, Ladekabel und Handylage, ob du wirklich aufgestanden bist – sonst klingelt ein Nachwecker.

## Grenzen des lokalen Modells

Apples On-Device-Modell ist klein (~3 Mrd. Parameter, ~4k Tokens Kontext): gut für Termine, Erinnerungen, Wetter, Musik und das Briefing, schwächer bei langen Gesprächen und mehrstufiger Planung. Läuft der Kontext voll, startet OSKAR intern eine frische Sitzung. Bilder (Mac-Bildschirmsteuerung) kann es nicht.

## Was Plattformen erlauben – und was nicht

- **iPhone/iPad können nicht „wie ein Nutzer“ fremde Apps bedienen.** iOS isoliert jede App; es gibt keine API für fremde Klicks oder Bildschirmzugriff. OSKAR nutzt dort Systemdaten (Kalender, Erinnerungen, Standort), URL-Schemata und App Intents. Volle Bedienung gibt es nur auf dem Mac.
- **Spotify-Autoplay**: Ohne Zugangsdaten öffnet OSKAR die Spotify-Suche. Mit Client-ID/Secret (developer.spotify.com) findet er den exakten Track und öffnet ihn direkt. Garantiertes Autoplay mit Lautstärke-Fade braucht als nächsten Schritt das Spotify iOS SDK (App Remote) mit Nutzer-Login.
- **Stimme**: Apple-Stimmen. Damit es natürlich klingt, auf jedem Gerät eine **Premium**-Stimme für Deutsch und Englisch laden (Einstellungen → Bedienungshilfen → Gesprochene Inhalte → Stimmen). Die App wählt automatisch die beste.
- **Mac-Wecker**: AlarmKit gibt es nur auf iOS. Auf dem Mac: Kurzbefehle → Automation → Tageszeit → „Morning Briefing starten“.

## Mögliche nächste Schritte

- Spotify iOS SDK für echtes Autoplay und sanftes Einblenden
- Streaming-Antworten, damit OSKAR schon während des Denkens zu sprechen beginnt
- Wake-Word „Hey OSKAR“ (on-device Keyword-Erkennung)
- Gemeinsamer Verlauf zwischen Geräten über iCloud (CloudKit)
- Mail-, Notizen- und Home-Werkzeuge
