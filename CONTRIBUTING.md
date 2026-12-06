# Mitmachen

Danke für dein Interesse an OSKAR! Fehlerberichte, Ideen und Pull Requests sind willkommen.

## Fehler melden & Ideen

- **Fehler:** Issue mit der Vorlage „Fehler“ – Gerät, Betriebssystem, gewähltes Gehirn und Schritte zum Nachstellen.
- **Ideen:** Issue mit der Vorlage „Idee“.
- **Sicherheitslücken** bitte nicht öffentlich, sondern wie in [SECURITY.md](SECURITY.md) beschrieben.

## Entwicklung

1. Fork anlegen, `./Tools/fetch-thorsten.sh` ausführen, `OSKAR.xcodeproj` in Xcode 26 öffnen.
2. Eigenes Team und eigene Bundle-ID unter *Signing & Capabilities* setzen (nicht committen).
3. Branch von `main`: `feature/…` oder `fix/…`.
4. Tests der Bibliothek: `cd Packages/SilentSpeechKit && swift test`.

## Regeln

- **Keine Geheimnisse** committen: API-Schlüssel gehören in den Schlüsselbund, nie in Code, Plist oder Tests.
- **Keine großen Binärdateien:** Modelle und Fremdcode bleiben in `Vendor/` bzw. werden per Skript erzeugt.
- Code-Stil wie im Bestand: Swift, SwiftUI, `@Observable`, Kommentare und UI-Texte auf Deutsch.
- Ein Pull Request = ein Thema; kurz beschreiben, was sich ändert und wie es getestet wurde (Gerät/Simulator).
- Mit einem Beitrag stimmst du zu, dass er unter der Lizenz des Projekts (PolyForm Noncommercial 1.0.0) veröffentlicht wird.

## Verhalten

Bitte freundlich, respektvoll und sachlich bleiben – siehe [CODE_OF_CONDUCT.md](CODE_OF_CONDUCT.md).
