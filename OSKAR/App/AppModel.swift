import Foundation
import Observation

struct ChatLine: Identifiable, Equatable {
    enum Role { case user, oskar, system }
    let id = UUID()
    let role: Role
    let text: String
}

/// Zentrale App-Logik: verbindet Agent, Stimme, Schwarm und SafeWake.
@MainActor
@Observable
final class AppModel {
    var lines: [ChatLine] = []
    var status = ""
    var partial = ""
    var isBusy = false
    var voiceMode = false
    var lastBriefing: Briefing?
    /// Welches Modell zuletzt geantwortet hat ("lokal", "KIT KI-Toolbox", "Claude").
    var backendLabel = ""

    private let agent = Assistant()
    private var voiceTask: Task<Void, Never>?

    init() {
        agent.onStatus = { [weak self] s in self?.status = s }
        NotificationCenter.default.addObserver(forName: .startSafeWake, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.runSafeWake() }
        }
    }

    /// True, wenn gerade kein einziges Modell nutzbar ist.
    var needsSetup: Bool { (try? Assistant.plan()) == nil }

    /// Nach dem Start prüfen, ob die App von einem Wecker/Kurzbefehl geöffnet wurde.
    func onLaunch() {
        agent.prewarm()
        if SafeWakeTrigger.consumePending() { runSafeWake() }
    }

    // MARK: Text & Sprache

    @discardableResult
    func send(_ text: String, speak: Bool = true) async -> String? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        lines.append(.init(role: .user, text: text))
        isBusy = true
        status = "Denke nach …"
        SwarmSignal.shared.mode = .thinking
        defer { isBusy = false; status = "" }
        do {
            let answer = try await agent.ask(text)
            backendLabel = agent.lastBackend?.rawValue ?? ""
            lines.append(.init(role: .oskar, text: answer))
            if speak { await SpeechOutput.shared.speak(answer) } else { SwarmSignal.shared.mode = .idle }
            return answer
        } catch {
            lines.append(.init(role: .system, text: error.localizedDescription))
            SwarmSignal.shared.mode = .idle
            return nil
        }
    }

    func submitTyped(_ text: String) {
        Task { await send(text, speak: voiceMode) }
    }

    /// Einmal zuhören, dann antworten.
    func listenOnce() {
        guard !isBusy else { return }
        SpeechOutput.shared.stop()
        Task {
            do {
                SpeechInput.shared.onPartial = { [weak self] in self?.partial = $0 }
                let heard = try await SpeechInput.shared.listen()
                partial = ""
                await send(heard)
            } catch {
                partial = ""
                if !(error is CancellationError) { lines.append(.init(role: .system, text: error.localizedDescription)) }
            }
        }
    }

    /// Sprachmodus: hören → denken → sprechen → wieder hören, bis ausgeschaltet.
    func toggleVoiceMode() {
        voiceMode.toggle()
        voiceTask?.cancel()
        guard voiceMode else {
            SpeechInput.shared.cancel()
            SpeechOutput.shared.stop()
            return
        }
        voiceTask = Task {
            var silentRounds = 0
            SpeechInput.shared.onPartial = { [weak self] in self?.partial = $0 }
            while voiceMode && !Task.isCancelled {
                do {
                    let heard = try await SpeechInput.shared.listen()
                    partial = ""
                    if heard.isEmpty {
                        silentRounds += 1
                        if silentRounds >= 3 { voiceMode = false }
                        continue
                    }
                    silentRounds = 0
                    let lower = heard.lowercased()
                    if ["stopp", "stop", "danke oskar", "thanks oskar", "ende"].contains(where: lower.hasSuffix) {
                        voiceMode = false
                        await SpeechOutput.shared.speak(Prefs.language.hasPrefix("en") ? "Okay, talk soon." : "Alles klar, bis gleich.")
                        break
                    }
                    await send(heard)
                } catch {
                    partial = ""
                    if !(error is CancellationError) {
                        lines.append(.init(role: .system, text: error.localizedDescription))
                        voiceMode = false
                    }
                    break
                }
            }
        }
    }

    func newConversation() {
        agent.reset()
        lines.removeAll()
    }

    // MARK: SafeWake

    func runSafeWake() {
        guard !isBusy else { return }
        Task {
            isBusy = true
            status = "Bereite dein Briefing vor …"
            SwarmSignal.shared.mode = .thinking
            defer { isBusy = false; status = "" }
            do {
                let b = try await BriefingService.generate()
                lastBriefing = b
                lines.append(.init(role: .oskar, text: b.briefing))
                await SpeechOutput.shared.speak(b.briefing)
                status = "♪ \(b.song_query)"
                let result = await SpotifyService.play(query: b.song_query)
                lines.append(.init(role: .system, text: "\(result) – \(b.song_reason)"))
                Prefs.recentSongs = Prefs.recentSongs + [b.song_query]
            } catch {
                SwarmSignal.shared.mode = .idle
                lines.append(.init(role: .system, text: "SafeWake: \(error.localizedDescription)"))
            }
        }
    }
}
