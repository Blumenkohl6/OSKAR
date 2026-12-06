import Foundation
#if os(iOS)
import UIKit
import AVFoundation
#endif

/// Hält OSKAR wach, wenn er eine andere App öffnet (Google Maps, WhatsApp …), damit die Antwort danach
/// trotzdem noch gesprochen wird. Ohne das würde iOS OSKAR wenige Sekunden nach dem App-Wechsel anhalten –
/// meist bevor das Modell fertig geantwortet hat.
///
/// Ablauf: vor dem Öffnen `hold()` → Hintergrundzeit + stille Audiowiedergabe (mischt sich mit anderen Apps,
/// hält die App laufend) → nach dem Vorlesen `release()`; spätestens nach 60 s von selbst.
@MainActor
enum BackgroundSpeech {
    #if os(iOS)
    private static var task: UIBackgroundTaskIdentifier = .invalid
    private static var engine: AVAudioEngine?
    private static var player: AVAudioPlayerNode?
    private static var timeout: Task<Void, Never>?
    #endif

    /// Wann zuletzt eine andere App geöffnet wurde – die Antwort startet frühestens 2 s danach,
    /// damit OSKAR nicht in den App-Wechsel hineinspricht.
    private(set) static var openedAt: Date?

    /// Wartet, bis seit dem App-Wechsel mindestens 2 Sekunden vergangen sind.
    static func waitAfterSwitch() async {
        guard let t = openedAt else { return }
        let rest = 2 - Date().timeIntervalSince(t)
        if rest > 0 { try? await Task.sleep(for: .seconds(rest)) }
    }

    static var isHolding: Bool {
        #if os(iOS)
        return engine != nil
        #else
        return false
        #endif
    }

    static func hold() {
        openedAt = Date()
        #if os(iOS)
        if task == .invalid {
            task = UIApplication.shared.beginBackgroundTask(withName: "OSKAR-Antwort") { release() }
        }
        if engine == nil {
            let s = AVAudioSession.sharedInstance()
            try? s.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try? s.setActive(true)
            let e = AVAudioEngine(), p = AVAudioPlayerNode()
            e.attach(p)
            let fmt = AVAudioFormat(standardFormatWithSampleRate: 22050, channels: 1)!
            e.connect(p, to: e.mainMixerNode, format: fmt)
            if let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: 22050) {
                buf.frameLength = 22050 // eine Sekunde Stille, endlos
                if (try? e.start()) != nil {
                    p.scheduleBuffer(buf, at: nil, options: .loops)
                    p.play()
                    engine = e; player = p
                }
            }
        }
        timeout?.cancel()
        timeout = Task { @MainActor in
            try? await Task.sleep(for: .seconds(60))
            if !Task.isCancelled { release() }
        }
        #endif
    }

    static func release() {
        openedAt = nil
        #if os(iOS)
        timeout?.cancel(); timeout = nil
        if let e = engine {
            player?.stop(); e.stop()
            engine = nil; player = nil
            if !SpeechOutput.shared.isSpeaking {
                try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            }
        }
        if task != .invalid {
            UIApplication.shared.endBackgroundTask(task)
            task = .invalid
        }
        #endif
    }
}
