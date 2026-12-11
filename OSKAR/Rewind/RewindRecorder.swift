#if os(macOS)
import AppKit
import ScreenCaptureKit
import Vision
import Carbon
import ImageIO
import UniformTypeIdentifiers
import Observation

extension Prefs {
    private static var ud: UserDefaults { .standard }
    /// Rewind: Bildschirm und Abläufe lokal festhalten, um später nachzuschauen.
    static var rewindOn: Bool {
        get { ud.bool(forKey: "rewindOn") }
        set { ud.set(newValue, forKey: "rewindOn") }
    }
    /// Alle so viele Sekunden ein Moment (10…120).
    static var rewindInterval: Int {
        get { ud.object(forKey: "rewindInterval") != nil ? min(120, max(10, ud.integer(forKey: "rewindInterval"))) : 20 }
        set { ud.set(min(120, max(10, newValue)), forKey: "rewindInterval") }
    }
    /// So viele Tage aufheben.
    static var rewindDays: Int {
        get { ud.object(forKey: "rewindDays") != nil ? min(30, max(1, ud.integer(forKey: "rewindDays"))) : 7 }
        set { ud.set(min(30, max(1, newValue)), forKey: "rewindDays") }
    }
    /// Apps, die nie aufgenommen werden (Bundle-IDs).
    static var rewindExcludedApps: [String] {
        get { ud.stringArray(forKey: "rewindExcludedApps") ?? RewindRecorder.defaultExcludedApps }
        set { ud.set(newValue, forKey: "rewindExcludedApps") }
    }
    /// Steht eins dieser Wörter im Fenstertitel, wird nicht aufgenommen.
    static var rewindExcludedWords: [String] {
        get { ud.stringArray(forKey: "rewindExcludedWords") ?? RewindRecorder.defaultExcludedWords }
        set { ud.set(newValue, forKey: "rewindExcludedWords") }
    }
}

/// Hält fest, was auf dem Mac passiert: alle paar Sekunden ein Bildschirmfoto mit erkanntem Text (Vision, auf dem Gerät),
/// App-Wechsel, Fenster und OSKARs eigene Aktionen. Durchsuchbar über die Zeitleiste und für OSKAR („Was hatte ich
/// gestern um 15 Uhr offen?“). Passwortfelder, ausgeschlossene Apps und Fenster mit Sperrwörtern werden nie aufgenommen.
@MainActor
@Observable
final class RewindRecorder {
    static let shared = RewindRecorder()

    nonisolated static let defaultExcludedApps = [
        "com.1password.1password", "com.agilebits.onepassword7", "com.bitwarden.desktop", "com.apple.keychainaccess",
        "com.apple.Passwords", "org.keepassxc.keepassxc", "com.dashlane.dashlanephonefinal",
    ]
    nonisolated static let defaultExcludedWords = ["Privates Surfen", "Private Browsing", "Inkognito", "Incognito", "Online-Banking", "Sparkasse", "Volksbank", "PayPal"]

    /// Was gerade los ist (für die Einstellungen).
    private(set) var status = ""
    private(set) var pausedUntil: Date?
    private(set) var todayCount = 0

    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var busy = false
    @ObservationIgnored private var lastThumb: [UInt8] = []
    @ObservationIgnored private var lastKey = ""
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var lastPrune = Date.distantPast
    @ObservationIgnored private let store = RewindStore.shared

    private init() {}

    var isRecording: Bool { timer != nil && !isPaused }
    var isPaused: Bool { pausedUntil.map { $0 > Date() } ?? false }

    func start() {
        guard Prefs.rewindOn, timer == nil else { return }
        let t = Timer(timeInterval: TimeInterval(Prefs.rewindInterval), repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.capture() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
        let ws = NSWorkspace.shared.notificationCenter
        observers.append(ws.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { n in
            let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            Task { @MainActor in RewindRecorder.shared.appSwitched(app) }
        })
        status = "Nimmt auf – alle \(Prefs.rewindInterval) Sekunden"
        Task { await capture() }
        SpotifyService.log("Rewind: an")
    }

    func stop() {
        timer?.invalidate(); timer = nil
        observers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        observers = []
        status = "Aus"
    }

    func restart() { stop(); start() }

    func pause(minutes: Int) {
        pausedUntil = Date().addingTimeInterval(Double(minutes) * 60)
        status = "Pausiert bis \(Self.time(pausedUntil!))"
    }

    func resume() {
        pausedUntil = nil
        status = timer == nil ? "Aus" : "Nimmt auf – alle \(Prefs.rewindInterval) Sekunden"
    }

    /// OSKAR hat etwas getan (aus dem Werkzeug-Protokoll).
    func noteAction(_ tool: String, detail: String) {
        guard timer != nil, !isPaused else { return }
        store.addEvent("oskar", app: "OSKAR", detail: "\(tool): \(detail.prefix(200))")
    }

    func note(_ kind: String, _ detail: String) {
        guard timer != nil else { return }
        store.addEvent(kind, app: "", detail: detail)
    }

    private func appSwitched(_ app: NSRunningApplication?) {
        guard let app, timer != nil, !isPaused, !Self.excluded(app.bundleIdentifier ?? "") else { return }
        store.addEvent("app", app: app.localizedName ?? "", detail: "")
    }

    // MARK: Aufnahme

    private func capture() async {
        guard !busy, timer != nil else { return }
        if isPaused { return }
        if pausedUntil != nil { resume() }
        busy = true
        defer { busy = false }
        if Date().timeIntervalSince(lastPrune) > 3600 {
            lastPrune = Date()
            let days = Prefs.rewindDays
            Task.detached(priority: .background) { RewindStore.shared.prune(days: days) }
        }
        // Niemand da oder Bildschirm aus → nichts aufnehmen
        let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
        #if DEBUG
        let ignoreIdle = UserDefaults.standard.bool(forKey: "rewindIgnoreIdle")
        #else
        let ignoreIdle = false
        #endif
        if idle > 180, !ignoreIdle { status = "Wartet – keine Eingabe"; return }
        if CGSessionCopyCurrentDictionary().flatMap({ ($0 as NSDictionary)["CGSSessionScreenIsLocked"] as? Bool }) == true { status = "Wartet – Bildschirm gesperrt"; return }
        // Passwortfeld aktiv → nie aufnehmen
        if IsSecureEventInputEnabled() { status = "Pausiert – Passwortfeld aktiv"; return }
        guard CGPreflightScreenCaptureAccess() else { status = "Keine Erlaubnis für Bildschirmaufnahme"; return }

        guard let front = NSWorkspace.shared.frontmostApplication else { return }
        let bundle = front.bundleIdentifier ?? ""
        let app = front.localizedName ?? ""
        if Self.excluded(bundle) { status = "Pausiert – \(app) wird nicht aufgenommen"; return }
        let (title, document) = Self.windowInfo(front.processIdentifier)
        if let word = Prefs.rewindExcludedWords.first(where: { !$0.isEmpty && title.localizedCaseInsensitiveContains($0) }) {
            status = "Pausiert – „\(word)“ im Fenster"; return
        }

        guard let image = await Self.screenshot() else { status = "Bildschirmfoto fehlgeschlagen"; return }
        // Unverändert seit dem letzten Moment? Dann nichts speichern.
        let thumb = Self.thumbnail(image)
        let key = app + "|" + title
        if key == lastKey, Self.difference(thumb, lastThumb) < 1.5 { status = "Nimmt auf – nichts Neues"; return }
        lastThumb = thumb
        lastKey = key

        let time = Date()
        await Task.detached(priority: .utility) {
            let text = Self.recognizeText(image)
            guard let heic = Self.encode(image) else { return }
            RewindStore.shared.addFrame(time: time, app: app, bundle: bundle, title: title, document: document, text: text, image: heic)
        }.value
        todayCount += 1
        #if DEBUG
        SpotifyService.log("Rewind: Moment gespeichert (\(app))")
        #endif
        status = "Nimmt auf – zuletzt \(Self.time(time)) (\(app))"
    }

    static func excluded(_ bundle: String) -> Bool {
        bundle == Bundle.main.bundleIdentifier || Prefs.rewindExcludedApps.contains(bundle)
    }

    /// Bildschirm mit dem aktiven Fenster, ohne OSKAR und ohne ausgeschlossene Apps (auch im Hintergrund).
    private static func screenshot() async -> CGImage? {
        guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true) else { return nil }
        let mainID = (NSScreen.main?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
        guard let display = content.displays.first(where: { $0.displayID == mainID }) ?? content.displays.first else { return nil }
        let hidden = content.applications.filter { excluded($0.bundleIdentifier) }
        let filter = SCContentFilter(display: display, excludingApplications: hidden, exceptingWindows: [])
        let config = SCStreamConfiguration()
        let width = min(2048, display.width * 2)
        config.width = width
        config.height = width * display.height / display.width
        config.showsCursor = false
        return try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
    }

    private static func windowInfo(_ pid: pid_t) -> (title: String, document: String) {
        guard AXIsProcessTrusted() else { return ("", "") }
        let app = AXUIElementCreateApplication(pid)
        var w: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &w) == .success,
              let window = w, CFGetTypeID(window) == AXUIElementGetTypeID() else { return ("", "") }
        var t: CFTypeRef?, d: CFTypeRef?
        _ = AXUIElementCopyAttributeValue(window as! AXUIElement, kAXTitleAttribute as CFString, &t)
        _ = AXUIElementCopyAttributeValue(window as! AXUIElement, kAXDocumentAttribute as CFString, &d)
        let doc = (d as? String).flatMap { URL(string: $0)?.path(percentEncoded: false) } ?? ""
        return ((t as? String) ?? "", doc)
    }

    nonisolated static func recognizeText(_ image: CGImage) -> String {
        let r = VNRecognizeTextRequest()
        r.recognitionLevel = .accurate
        r.recognitionLanguages = ["de-DE", "en-US"]
        r.usesLanguageCorrection = true
        try? VNImageRequestHandler(cgImage: image).perform([r])
        return (r.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
    }

    /// HEIC, höchstens 1600 px breit – gut lesbar, ca. 100–200 KB.
    nonisolated static func encode(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.heic.identifier as CFString, 1, nil) else { return nil }
        let opts: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.55]
        let scaled = scale(image, maxWidth: 1600) ?? image
        CGImageDestinationAddImage(dest, scaled, opts as CFDictionary)
        return CGImageDestinationFinalize(dest) ? data as Data : nil
    }

    nonisolated private static func scale(_ image: CGImage, maxWidth: Int) -> CGImage? {
        guard image.width > maxWidth else { return image }
        let h = image.height * maxWidth / image.width
        guard let ctx = CGContext(data: nil, width: maxWidth, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: maxWidth, height: h))
        return ctx.makeImage()
    }

    /// 64×36 Graustufen – zum Erkennen, ob sich etwas geändert hat.
    private static func thumbnail(_ image: CGImage) -> [UInt8] {
        var px = [UInt8](repeating: 0, count: 64 * 36)
        px.withUnsafeMutableBytes { buf in
            guard let ctx = CGContext(data: buf.baseAddress, width: 64, height: 36, bitsPerComponent: 8, bytesPerRow: 64,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: 64, height: 36))
        }
        return px
    }

    private static func difference(_ a: [UInt8], _ b: [UInt8]) -> Double {
        guard a.count == b.count, !a.isEmpty else { return .infinity }
        var s = 0
        for i in a.indices { s += abs(Int(a[i]) - Int(b[i])) }
        return Double(s) / Double(a.count)
    }

    static func time(_ d: Date) -> String {
        let f = DateFormatter(); f.dateFormat = "HH:mm"; return f.string(from: d)
    }
}
#endif
