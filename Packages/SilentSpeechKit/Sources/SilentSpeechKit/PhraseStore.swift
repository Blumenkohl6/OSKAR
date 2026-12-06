import Foundation

/// Speichert angelernte Sätze als JSON (Standard: Application Support/SilentSpeechKit/phrases.json).
public struct PhraseStore: Sendable {
    public let url: URL

    public init(url: URL? = nil) {
        if let url { self.url = url; return }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        self.url = base.appendingPathComponent("SilentSpeechKit", isDirectory: true).appendingPathComponent("phrases.json")
    }

    public func load() -> [Phrase] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder().decode([Phrase].self, from: data)) ?? []
    }

    public func save(_ phrases: [Phrase]) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(phrases).write(to: url, options: .atomic)
    }
}
