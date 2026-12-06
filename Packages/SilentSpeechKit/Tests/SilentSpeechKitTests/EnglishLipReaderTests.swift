import XCTest
@testable import SilentSpeechKit

/// Läuft nur, wenn AVSR_DIR auf einen Ordner mit kompilierten Modellen und `sample.gray` (88×88, 25 fps) zeigt.
final class EnglishLipReaderTests: XCTestCase {
    func testDecodesSample() async throws {
        guard let dir = ProcessInfo.processInfo.environment["AVSR_DIR"] else { throw XCTSkip("AVSR_DIR nicht gesetzt") }
        let d = URL(fileURLWithPath: dir)
        let reader = try EnglishLipReader(encoder: d.appendingPathComponent("AVSREncoder.mlmodelc"),
                                          decoder: d.appendingPathComponent("AVSRDecoder.mlmodelc"),
                                          vocabulary: d.appendingPathComponent("avsr_vocab.txt"))
        let gray = try Data(contentsOf: d.appendingPathComponent("sample.gray"))
        let clip = MouthClip(gray: gray, count: gray.count / (88 * 88), fps: 25)
        let t = Date()
        let text = try await reader.read(clip)
        print("AVSR:", text, String(format: "%.2f s", Date().timeIntervalSince(t)))
        XCTAssertTrue(text.lowercased().contains("came out this weekend"), text)
    }

    func testSentenceCase() {
        XCTAssertEqual(EnglishLipReader.sentenceCase("HELLO I'M HERE"), "Hello I'm here")
    }
}
